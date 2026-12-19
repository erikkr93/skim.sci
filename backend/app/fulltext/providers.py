"""Concrete full-text acquisition providers for skim.sci."""

from __future__ import annotations

import logging
import re
import xml.etree.ElementTree as ET
from typing import Any, Literal

import httpx

from app.fulltext.base import (
    MAX_PDF_BYTES,
    VALID_FULLTEXT_SOURCES,
    FullTextProvider,
    extract_pdf_markdown,
    is_valid_pdf,
)
from app.models import FullTextResult

logger = logging.getLogger(__name__)

EUROPE_PMC_SEARCH_URL = "https://www.ebi.ac.uk/europepmc/webservices/rest/search"
EUROPE_PMC_FULLTEXT_URL = "https://www.ebi.ac.uk/europepmc/webservices/rest/{pmcid}/fullTextXML"
ARXIV_PDF_URL = "https://arxiv.org/pdf/{arxiv_id}.pdf"
UNPAYWALL_API_URL = "https://api.unpaywall.org/v2/{doi}"

USER_AGENT = "skim.sci/0.1 (scientific literature tracker)"

_SKIP_SECTION_TAGS = frozenset(
    {
        "back",
        "ref-list",
        "ack",
        "fn-group",
        "glossary",
        "app-group",
        "bio",
        "author-notes",
        "permissions",
    }
)

_SKIP_SEC_TYPES = frozenset(
    {
        "references",
        "ref-list",
        "bibliography",
        "acknowledgments",
        "acknowledgements",
        "funding",
        "funding-information",
        "conflict-of-interest",
        "coi-statement",
        "competing-interests",
        "ethics-statement",
        "data-availability",
        "supplementary-material",
        "author-contributions",
        "abbreviations",
        "glossary",
    }
)

_SKIP_HEADING_RE = re.compile(
    r"^\s*("
    r"references?|bibliography|acknowledg(?:e)?ments?|funding|"
    r"competing interests?|conflict(?:s)? of interest|"
    r"author contributions?|ethics(?: statement)?|"
    r"data availability|supplementary(?: material| information)?|"
    r"abbreviations?|glossary"
    r")\s*$",
    re.IGNORECASE,
)

_WHITESPACE_RE = re.compile(r"\s+")

FullTextSourceLiteral = Literal[
    "none",
    "epmc_xml",
    "arxiv_src",
    "oa_pdf",
    "manual_upload",
    "bibsam_institutional",
]


def _local_tag(tag: str) -> str:
    """Strip XML namespace prefix from an ElementTree tag."""
    if "}" in tag:
        return tag.rsplit("}", 1)[1]
    return tag


def _normalize_ws(text: str) -> str:
    return _WHITESPACE_RE.sub(" ", text).strip()


def _extract_inline_text(elem: ET.Element) -> str:
    """Extract readable inline text from a JATS element while skipping citation noise."""
    parts: list[str] = []
    if elem.text:
        parts.append(elem.text)
    for child in elem:
        tag = _local_tag(child.tag)
        ref_type = (child.attrib.get("ref-type") or "").lower()
        if tag == "xref" and ref_type in {"bibr", "fn", "aff", "corresp"}:
            # Skip citation superscript noise, but preserve trailing prose.
            pass
        elif tag in {"table-wrap-group", "fig", "supplementary-material"}:
            pass
        else:
            parts.append(_extract_inline_text(child))
        if child.tail:
            parts.append(child.tail)
    return "".join(parts)


def _render_section_blocks(elem: ET.Element, depth: int, blocks: list[str]) -> None:
    """Recursively render JATS body/section elements into Markdown blocks."""
    for child in elem:
        tag = _local_tag(child.tag)
        if tag in _SKIP_SECTION_TAGS:
            continue

        if tag == "sec":
            sec_type = (child.attrib.get("sec-type") or "").lower().replace("_", "-")
            if sec_type in _SKIP_SEC_TYPES:
                continue

            title_elem = None
            for sub in child:
                if _local_tag(sub.tag) == "title":
                    title_elem = sub
                    break

            title_text = (
                _normalize_ws(_extract_inline_text(title_elem)) if title_elem is not None else ""
            )
            if title_text and _SKIP_HEADING_RE.match(title_text):
                continue

            if title_text:
                heading_level = min(6, max(2, depth))
                blocks.append(f"{'#' * heading_level} {title_text}")

            _render_section_blocks(child, depth + 1, blocks)
        elif tag == "p":
            para = _normalize_ws(_extract_inline_text(child))
            if para:
                blocks.append(para)
        elif tag == "list":
            for item in child:
                if _local_tag(item.tag) == "list-item":
                    item_text = _normalize_ws(_extract_inline_text(item))
                    if item_text:
                        blocks.append(f"- {item_text}")
        elif tag == "title":
            # Rendered by parent <sec> handling above.
            continue
        else:
            _render_section_blocks(child, depth, blocks)


def parse_jats_xml_to_markdown(xml_text: str) -> str:
    """Parse Europe PMC JATS full-text XML into clean structured Markdown."""
    if not xml_text or not xml_text.strip():
        return ""

    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        logger.warning("Failed to parse Europe PMC JATS XML", exc_info=True)
        return ""

    blocks: list[str] = []

    title_elem = next((el for el in root.iter() if _local_tag(el.tag) == "article-title"), None)
    if title_elem is not None:
        title = _normalize_ws(_extract_inline_text(title_elem))
        if title:
            blocks.append(f"# {title}")

    abstract_elems = [el for el in root.iter() if _local_tag(el.tag) == "abstract"]
    if abstract_elems:
        abstract_blocks: list[str] = []
        for ab in abstract_elems:
            _render_section_blocks(ab, 3, abstract_blocks)
        if abstract_blocks:
            blocks.append("## Abstract")
            blocks.extend(abstract_blocks)

    body_elem = next((el for el in root.iter() if _local_tag(el.tag) == "body"), None)
    if body_elem is not None:
        _render_section_blocks(body_elem, 2, blocks)

    return "\n\n".join(blocks).strip()


def _normalize_pmcid(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip().upper()
    if not cleaned:
        return None
    if cleaned.startswith("PMC") and cleaned[3:].isdigit():
        return cleaned
    if cleaned.isdigit():
        return f"PMC{cleaned}"
    return None


def _normalize_arxiv_id(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip()
    if not cleaned:
        return None
    cleaned = re.sub(r"^https?://arxiv\.org/(abs|pdf)/", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"^arxiv:", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"\.pdf$", "", cleaned, flags=re.IGNORECASE)
    return cleaned.strip() or None


def _download_pdf_bytes(
    url: str,
    *,
    client: httpx.Client | None,
    timeout: float,
    max_bytes: int,
) -> bytes | None:
    """Download a PDF with strict streaming size cap and %PDF magic validation."""
    headers = {"User-Agent": USER_AGENT, "Accept": "application/pdf,*/*;q=0.8"}

    def _stream_with(http_client: httpx.Client) -> bytes | None:
        with http_client.stream("GET", url, headers=headers, follow_redirects=True) as resp:
            if resp.status_code != 200:
                logger.debug("PDF download returned HTTP %s for %s", resp.status_code, url)
                return None

            content_length = resp.headers.get("content-length")
            if content_length and content_length.isdigit() and int(content_length) > max_bytes:
                logger.warning("Skipping PDF exceeding %d bytes at %s", max_bytes, url)
                return None

            chunks: list[bytes] = []
            total = 0
            for chunk in resp.iter_bytes():
                total += len(chunk)
                if total > max_bytes:
                    logger.warning("Aborting PDF download exceeding %d bytes at %s", max_bytes, url)
                    return None
                chunks.append(chunk)

            data = b"".join(chunks)
            if not is_valid_pdf(data):
                logger.debug("Downloaded content from %s is not a valid PDF", url)
                return None
            return data

    try:
        if client is not None:
            return _stream_with(client)
        with httpx.Client(timeout=timeout, follow_redirects=True) as owned_client:
            return _stream_with(owned_client)
    except httpx.HTTPError:
        logger.warning("HTTP error downloading PDF from %s", url, exc_info=True)
        return None


class StorageUploadProvider(FullTextProvider):
    """Loads previously stored full text (manual uploads or cached downloads) from Storage."""

    name = "storage_upload"

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        storage_path = work.get("fulltext_storage_path")
        if not storage_path or not isinstance(storage_path, str):
            return None

        try:
            content = repo.download_fulltext(storage_path)
        except Exception:
            logger.warning(
                "Failed to download stored fulltext at %s for work %s",
                storage_path,
                work.get("id"),
                exc_info=True,
            )
            return None

        if not content:
            return None

        raw_source = work.get("fulltext_source")
        if isinstance(raw_source, str) and raw_source in VALID_FULLTEXT_SOURCES:
            source: FullTextSourceLiteral = raw_source  # type: ignore[assignment]
        else:
            source = "manual_upload"

        lower_path = storage_path.lower()
        if lower_path.endswith(".pdf") or is_valid_pdf(content):
            return FullTextResult(
                source=source,
                text=extract_pdf_markdown(content),
                pdf_bytes=content,
                storage_path=storage_path,
                mime_type="application/pdf",
            )

        decoded = content.decode("utf-8", errors="replace").strip()
        if not decoded:
            return None
        mime_type = "text/markdown" if lower_path.endswith(".md") else "text/plain"
        return FullTextResult(
            source=source,
            text=decoded,
            storage_path=storage_path,
            mime_type=mime_type,
        )


class EuropePmcXmlProvider(FullTextProvider):
    """Fetches open-access JATS full-text XML from Europe PMC."""

    name = "epmc_xml"

    def __init__(self, timeout: float = 30.0, client: httpx.Client | None = None) -> None:
        self.timeout = timeout
        self._client = client

    def _get(self, url: str, params: dict[str, Any] | None = None) -> httpx.Response:
        headers = {"User-Agent": USER_AGENT}
        if self._client is not None:
            return self._client.get(url, params=params, headers=headers, follow_redirects=True)
        with httpx.Client(timeout=self.timeout, follow_redirects=True) as owned_client:
            return owned_client.get(url, params=params, headers=headers, follow_redirects=True)

    def _resolve_pmcid(self, work: dict[str, Any]) -> str | None:
        metadata = work.get("metadata")
        if isinstance(metadata, dict):
            for key in ("pmcid", "pmc_id", "PMCID"):
                pmcid = _normalize_pmcid(metadata.get(key))
                if pmcid:
                    return pmcid

        pmid = work.get("pmid")
        doi = work.get("doi")
        if isinstance(pmid, str) and pmid.strip():
            query = f"EXT_ID:{pmid.strip()} AND SRC:MED"
        elif isinstance(doi, str) and doi.strip():
            query = f'DOI:"{doi.strip()}"'
        else:
            return None

        try:
            resp = self._get(
                EUROPE_PMC_SEARCH_URL,
                params={"query": query, "format": "json", "pageSize": 1},
            )
            if resp.status_code != 200:
                return None
            payload = resp.json()
            results = payload.get("resultList", {}).get("result", [])
            if not results:
                return None
            return _normalize_pmcid(results[0].get("pmcid"))
        except (httpx.HTTPError, ValueError):
            logger.debug(
                "Europe PMC PMCID lookup failed for work %s", work.get("id"), exc_info=True
            )
            return None

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        pmcid = self._resolve_pmcid(work)
        if not pmcid:
            return None

        url = EUROPE_PMC_FULLTEXT_URL.format(pmcid=pmcid)
        try:
            resp = self._get(url)
        except httpx.HTTPError:
            logger.warning("Europe PMC fullTextXML request failed for %s", pmcid, exc_info=True)
            return None

        if resp.status_code != 200 or not resp.text:
            return None

        markdown = parse_jats_xml_to_markdown(resp.text)
        if not markdown:
            return None

        return FullTextResult(
            source="epmc_xml",
            text=markdown,
            mime_type="text/markdown",
        )


class ArxivSourceProvider(FullTextProvider):
    """Fetches arXiv PDF full text and extracts Markdown when pymupdf4llm is available."""

    name = "arxiv_src"

    def __init__(
        self,
        timeout: float = 45.0,
        max_bytes: int = MAX_PDF_BYTES,
        client: httpx.Client | None = None,
    ) -> None:
        self.timeout = timeout
        self.max_bytes = max_bytes
        self._client = client

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        arxiv_id = _normalize_arxiv_id(work.get("arxiv_id"))
        if not arxiv_id:
            return None

        url = ARXIV_PDF_URL.format(arxiv_id=arxiv_id)
        pdf_bytes = _download_pdf_bytes(
            url,
            client=self._client,
            timeout=self.timeout,
            max_bytes=self.max_bytes,
        )
        if not pdf_bytes:
            return None

        return FullTextResult(
            source="arxiv_src",
            text=extract_pdf_markdown(pdf_bytes),
            pdf_bytes=pdf_bytes,
            mime_type="application/pdf",
        )


class OpenAccessPdfProvider(FullTextProvider):
    """Fetches open-access PDFs via work.oa_url or the Unpaywall API."""

    name = "oa_pdf"

    def __init__(
        self,
        unpaywall_email: str | None = None,
        timeout: float = 45.0,
        max_bytes: int = MAX_PDF_BYTES,
        client: httpx.Client | None = None,
    ) -> None:
        self.unpaywall_email = unpaywall_email
        self.timeout = timeout
        self.max_bytes = max_bytes
        self._client = client

    def _resolve_unpaywall_urls(self, doi: str) -> list[str]:
        if not self.unpaywall_email:
            return []

        url = UNPAYWALL_API_URL.format(doi=doi.strip())
        headers = {"User-Agent": USER_AGENT}
        try:
            if self._client is not None:
                resp = self._client.get(
                    url, params={"email": self.unpaywall_email}, headers=headers
                )
            else:
                with httpx.Client(timeout=self.timeout, follow_redirects=True) as owned_client:
                    resp = owned_client.get(
                        url, params={"email": self.unpaywall_email}, headers=headers
                    )
            if resp.status_code != 200:
                return []
            data = resp.json()
        except (httpx.HTTPError, ValueError):
            logger.debug("Unpaywall lookup failed for DOI %s", doi, exc_info=True)
            return []

        urls: list[str] = []
        best = data.get("best_oa_location") or {}
        if isinstance(best, dict):
            for key in ("url_for_pdf", "url"):
                candidate = best.get(key)
                if isinstance(candidate, str) and candidate.startswith(("http://", "https://")):
                    urls.append(candidate)

        for loc in data.get("oa_locations") or []:
            if isinstance(loc, dict):
                candidate = loc.get("url_for_pdf")
                if isinstance(candidate, str) and candidate.startswith(("http://", "https://")):
                    urls.append(candidate)
        return urls

    def _candidate_urls(self, work: dict[str, Any]) -> list[str]:
        candidates: list[str] = []
        oa_url = work.get("oa_url")
        if isinstance(oa_url, str) and oa_url.strip().startswith(("http://", "https://")):
            candidates.append(oa_url.strip())

        doi = work.get("doi")
        if isinstance(doi, str) and doi.strip():
            candidates.extend(self._resolve_unpaywall_urls(doi))

        deduped: list[str] = []
        seen: set[str] = set()
        for url in candidates:
            if url not in seen:
                seen.add(url)
                deduped.append(url)
        return deduped

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        for url in self._candidate_urls(work):
            pdf_bytes = _download_pdf_bytes(
                url,
                client=self._client,
                timeout=self.timeout,
                max_bytes=self.max_bytes,
            )
            if pdf_bytes:
                return FullTextResult(
                    source="oa_pdf",
                    text=extract_pdf_markdown(pdf_bytes),
                    pdf_bytes=pdf_bytes,
                    mime_type="application/pdf",
                )
        return None


class BibsamInstitutionalProvider(FullTextProvider):
    """Future hook for Swedish Bibsam consortium institutional full-text access.

    Intended integration point for licensed institutional APIs and TDM endpoints
    (e.g., publisher-approved Text & Data Mining APIs such as Elsevier ScienceDirect
    TDM, Springer Nature TDM, Wiley TDM, or authenticated library resolver services)
    strictly respecting publisher terms of service and rate limits.
    """

    name = "bibsam_institutional"

    def __init__(self, enabled: bool = False, proxy_url: str | None = None) -> None:
        self.enabled = enabled
        self.proxy_url = proxy_url

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        if not self.enabled or not self.proxy_url:
            return None

        # TODO: Plug in approved institutional TDM / resolver adapters here:
        #   1. Resolve publisher DOI to an entitled Bibsam TDM API endpoint.
        #   2. Authenticate using institution-issued API credentials (never bypass paywalls).
        #   3. Fetch structured XML/PDF and return FullTextResult(source="bibsam_institutional").
        logger.info(
            "BibsamInstitutionalProvider enabled (%s) but no adapter is configured for work %s",
            self.proxy_url,
            work.get("id"),
        )
        return None
