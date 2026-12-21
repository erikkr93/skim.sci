"""Concrete full-text acquisition providers for skim.sci."""

from __future__ import annotations

import logging
import re
import xml.etree.ElementTree as ET
from typing import Any, Literal
from urllib.parse import parse_qsl, quote, urlencode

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
EUROPE_PMC_PPR_FULLTEXT_URL = (
    "https://www.ebi.ac.uk/europepmc/webservices/rest/PPR/{ppr_id}/fullTextXML"
)
EUROPE_PMC_BOOK_XML_URL = "https://www.ebi.ac.uk/europepmc/webservices/rest/{doc_id}/bookXML"
BIORXIV_DETAILS_URL = "https://api.biorxiv.org/details/{server}/{doi}/na/json"
ARXIV_PDF_URL = "https://arxiv.org/pdf/{arxiv_id}.pdf"
UNPAYWALL_API_URL = "https://api.unpaywall.org/v2/{doi}"
ELSEVIER_ARTICLE_URL = "https://api.elsevier.com/content/article/doi/{doi}"
WILEY_TDM_URL = "https://api.wiley.com/onlinelibrary/tdm/v1/articles/{doi}"
SPRINGER_OPENACCESS_JATS_URL = "https://api.springernature.com/openaccess/jats"
CROSSREF_WORKS_URL = "https://api.crossref.org/works/{doi}"
DOI_RESOLVE_URL = "https://doi.org/{doi}"

_WILEY_DOI_PREFIXES = ("10.1002/", "10.1111/", "10.1046/", "10.1359/")
_SPRINGER_DOI_PREFIXES = ("10.1007/", "10.1038/", "10.1186/", "10.1057/")
_CROSSREF_ALLOWED_CONTENT_TYPES = frozenset(
    {"application/pdf", "text/xml", "application/xml", "unspecified"}
)
_CROSSREF_ALLOWED_INTENDED_APPS = frozenset({"text-mining", "similarity-checking"})
_SKIP_STATUS_CODES = frozenset({401, 403, 429, 503})
_MAX_REDIRECT_HOPS = 6
_ELSEVIER_MIN_BODY_CHARS = 800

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


_BIORXIV_DOI_RE = re.compile(r"(10\.(?:1101|64898)/[^\s?#]+)", re.IGNORECASE)
_BIORXIV_VERSION_SUFFIX_RE = re.compile(r"(?:v\d+)?(?:\.full(?:\.pdf)?)?$", re.IGNORECASE)


def parse_jats_xml_to_markdown(xml_text: str) -> str:
    """Parse Europe PMC / bioRxiv JATS or book full-text XML into clean Markdown.

    Returns an empty string when no non-empty <body> or <book-body> prose exists,
    so metadata-only XML is never mistaken for full text.
    """
    if not xml_text or not xml_text.strip():
        return ""

    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        logger.warning("Failed to parse Europe PMC JATS XML", exc_info=True)
        return ""

    body_elem = next(
        (el for el in root.iter() if _local_tag(el.tag) in {"body", "book-body"}),
        None,
    )
    if body_elem is None:
        return ""

    body_blocks: list[str] = []
    _render_section_blocks(body_elem, 2, body_blocks)
    if not body_blocks:
        return ""

    blocks: list[str] = []

    title_elem = next(
        (el for el in root.iter() if _local_tag(el.tag) == "article-title"),
        None,
    )
    if title_elem is None:
        title_elem = next(
            (el for el in root.iter() if _local_tag(el.tag) == "book-title"),
            None,
        )
    if title_elem is None:
        for container in root.iter():
            if _local_tag(container.tag) in {"title-group", "book-part-meta", "book-title-group"}:
                title_elem = next(
                    (el for el in container.iter() if _local_tag(el.tag) == "title"),
                    None,
                )
                if title_elem is not None:
                    break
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

    blocks.extend(body_blocks)
    return "\n\n".join(blocks).strip()


def _normalize_epmc_id(value: Any, *, allow_bare_pmc_digits: bool = False) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip().upper()
    if not cleaned:
        return None
    if cleaned.startswith("PMC") and cleaned[3:].isdigit():
        return cleaned
    if cleaned.startswith("PPR") and cleaned[3:].isdigit():
        return cleaned
    if allow_bare_pmc_digits and cleaned.isdigit():
        return f"PMC{cleaned}"
    return None


def _normalize_pmcid(value: Any) -> str | None:
    return _normalize_epmc_id(value, allow_bare_pmc_digits=True)


def _text_looks_like_html(text: str) -> bool:
    prefix = text.lstrip()[:64].lower()
    return prefix.startswith(("<!doctype html", "<html"))


def _extract_biorxiv_doi_from_text(raw: Any) -> str | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    match = _BIORXIV_DOI_RE.search(raw.strip())
    if not match:
        return None
    doi = _BIORXIV_VERSION_SUFFIX_RE.sub("", match.group(1)).rstrip(".,;/)")
    return doi or None


def _detect_biorxiv_target(work: dict[str, Any]) -> tuple[str, list[str]] | None:
    """Return (clean_preprint_doi, ordered_servers) for bioRxiv/medRxiv works."""
    doi = _normalize_doi(work.get("doi"))
    oa_url = work.get("oa_url")
    venue = str(work.get("venue") or "").lower()
    metadata = work.get("metadata") if isinstance(work.get("metadata"), dict) else {}
    server_meta = str(metadata.get("server") or "").lower()
    oa_lower = str(oa_url or "").lower()

    is_biorxiv_prefix = bool(
        doi and (doi.lower().startswith("10.1101/") or doi.lower().startswith("10.64898/"))
    )
    mentions_server = (
        "biorxiv" in venue
        or "medrxiv" in venue
        or "biorxiv.org" in oa_lower
        or "medrxiv.org" in oa_lower
        or server_meta in {"biorxiv", "medrxiv"}
    )
    if not is_biorxiv_prefix and not mentions_server:
        return None

    clean_doi: str | None = None
    if doi and (doi.lower().startswith("10.1101/") or doi.lower().startswith("10.64898/")):
        clean_doi = _BIORXIV_VERSION_SUFFIX_RE.sub("", doi).rstrip("/")
    if not clean_doi:
        clean_doi = _extract_biorxiv_doi_from_text(oa_url)
    if not clean_doi:
        return None

    is_medrxiv = (
        "medrxiv" in venue or "medrxiv.org" in oa_lower or server_meta == "medrxiv"
    )
    ordered_servers = ["medrxiv", "biorxiv"] if is_medrxiv else ["biorxiv", "medrxiv"]
    return clean_doi, ordered_servers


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
    """Fetches open-access JATS/book full-text XML from Europe PMC (PMC and PPR preprints)."""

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

    def _resolve_epmc_candidates(self, work: dict[str, Any]) -> tuple[list[str], list[str]]:
        metadata = work.get("metadata")
        cached_ids: list[str] = []
        if isinstance(metadata, dict):
            for key in ("pmcid", "pmc_id", "PMCID"):
                cid = _normalize_epmc_id(metadata.get(key), allow_bare_pmc_digits=True)
                if cid and cid not in cached_ids:
                    cached_ids.append(cid)
            for key in ("epmc_id", "ppr_id", "preprint_id"):
                cid = _normalize_epmc_id(metadata.get(key), allow_bare_pmc_digits=False)
                if cid and cid not in cached_ids:
                    cached_ids.append(cid)
        if cached_ids:
            return cached_ids, []

        queries: list[str] = []
        pmid = work.get("pmid")
        if isinstance(pmid, str) and pmid.strip():
            queries.append(f"EXT_ID:{pmid.strip()} AND SRC:MED")
        clean_doi = _normalize_doi(work.get("doi"))
        if clean_doi:
            queries.append(f'DOI:"{clean_doi}"')
        if not queries:
            return [], []

        candidate_ids: list[str] = []
        direct_xml_urls: list[str] = []
        for query in queries:
            try:
                resp = self._get(
                    EUROPE_PMC_SEARCH_URL,
                    params={"query": query, "format": "json", "resultType": "core", "pageSize": 5},
                )
                if resp.status_code != 200:
                    continue
                payload = resp.json()
                results = payload.get("resultList", {}).get("result", [])
            except (httpx.HTTPError, ValueError):
                logger.debug(
                    "Europe PMC lookup failed for work %s (%s)",
                    work.get("id"),
                    query,
                    exc_info=True,
                )
                continue

            for item in results:
                if not isinstance(item, dict):
                    continue
                pmcid = _normalize_epmc_id(item.get("pmcid"), allow_bare_pmc_digits=True)
                if pmcid and pmcid not in candidate_ids:
                    candidate_ids.append(pmcid)

                raw_id = item.get("id")
                source_code = str(item.get("source") or "").upper()
                if isinstance(raw_id, str) and (
                    source_code == "PPR" or raw_id.strip().upper().startswith("PPR")
                ):
                    ppr_id = _normalize_epmc_id(raw_id, allow_bare_pmc_digits=False)
                    if ppr_id and ppr_id not in candidate_ids:
                        candidate_ids.append(ppr_id)

                url_list = (item.get("fullTextUrlList") or {}).get("fullTextUrl") or []
                for url_obj in url_list:
                    if not isinstance(url_obj, dict):
                        continue
                    doc_style = str(url_obj.get("documentStyle") or "").lower()
                    url = url_obj.get("url")
                    if (
                        doc_style in {"xml", "jats"}
                        and isinstance(url, str)
                        and url.startswith(("http://", "https://"))
                        and url not in direct_xml_urls
                    ):
                        direct_xml_urls.append(url)

            if candidate_ids or direct_xml_urls:
                break

        return candidate_ids, direct_xml_urls

    def _resolve_pmcid(self, work: dict[str, Any]) -> str | None:
        ids, _ = self._resolve_epmc_candidates(work)
        return ids[0] if ids else None

    def _candidate_xml_urls(self, candidate_ids: list[str], direct_xml_urls: list[str]) -> list[str]:
        urls: list[str] = []
        for cid in candidate_ids:
            if cid.startswith("PMC"):
                candidates = [EUROPE_PMC_FULLTEXT_URL.format(pmcid=cid)]
            elif cid.startswith("PPR"):
                candidates = [
                    EUROPE_PMC_FULLTEXT_URL.format(pmcid=cid),
                    EUROPE_PMC_PPR_FULLTEXT_URL.format(ppr_id=cid),
                    EUROPE_PMC_BOOK_XML_URL.format(doc_id=cid),
                ]
            else:
                candidates = []
            for url in candidates:
                if url not in urls:
                    urls.append(url)
        for url in direct_xml_urls:
            if url not in urls:
                urls.append(url)
        return urls

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        candidate_ids, direct_xml_urls = self._resolve_epmc_candidates(work)
        xml_urls = self._candidate_xml_urls(candidate_ids, direct_xml_urls)
        if not xml_urls:
            return None

        for url in xml_urls:
            try:
                resp = self._get(url)
            except httpx.HTTPError:
                logger.warning("Europe PMC fullTextXML request failed for %s", url, exc_info=True)
                continue

            if resp.status_code != 200 or not resp.text or _text_looks_like_html(resp.text):
                continue

            markdown = parse_jats_xml_to_markdown(resp.text)
            if markdown:
                return FullTextResult(
                    source="epmc_xml",
                    text=markdown,
                    mime_type="text/markdown",
                )

        return None


class BioRxivPreprintProvider(FullTextProvider):
    """Fetches bioRxiv / medRxiv full text via the official api.biorxiv.org details API."""

    name = "biorxiv_api"

    def __init__(
        self,
        timeout: float = 30.0,
        max_bytes: int = MAX_PDF_BYTES,
        client: httpx.Client | None = None,
    ) -> None:
        self.timeout = timeout
        self.max_bytes = max_bytes
        self._client = client

    def _get(self, url: str, *, accept: str = "*/*") -> httpx.Response:
        headers = {"User-Agent": USER_AGENT, "Accept": accept}
        if self._client is not None:
            return self._client.get(url, headers=headers, follow_redirects=True)
        with httpx.Client(timeout=self.timeout, follow_redirects=True) as owned_client:
            return owned_client.get(url, headers=headers, follow_redirects=True)

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        target = _detect_biorxiv_target(work)
        if target is None:
            return None
        clean_doi, ordered_servers = target
        slash_safe_doi = quote(clean_doi, safe="/")

        matched_server: str | None = None
        latest: dict[str, Any] | None = None
        for server in ordered_servers:
            details_url = BIORXIV_DETAILS_URL.format(server=server, doi=slash_safe_doi)
            try:
                resp = self._get(details_url, accept="application/json")
            except httpx.HTTPError:
                logger.debug("bioRxiv details lookup failed for %s", details_url, exc_info=True)
                continue
            if resp.status_code != 200:
                continue
            try:
                payload = resp.json()
            except ValueError:
                continue
            collection = payload.get("collection") if isinstance(payload, dict) else None
            if isinstance(collection, list) and collection and isinstance(collection[-1], dict):
                matched_server = server
                latest = collection[-1]
                break

        if not matched_server or latest is None:
            return None

        # Step A: Official jatsxml URL from api.biorxiv.org details payload
        jats_url = latest.get("jatsxml")
        if isinstance(jats_url, str) and jats_url.strip().startswith(("http://", "https://")):
            try:
                xml_resp = self._get(
                    jats_url.strip(), accept="application/xml, text/xml;q=0.9, */*;q=0.5"
                )
                if (
                    xml_resp.status_code == 200
                    and xml_resp.text
                    and not _text_looks_like_html(xml_resp.text)
                ):
                    markdown = parse_jats_xml_to_markdown(xml_resp.text)
                    if markdown:
                        return FullTextResult(
                            source="oa_pdf",
                            text=markdown,
                            mime_type="text/markdown",
                        )
            except httpx.HTTPError:
                logger.debug("bioRxiv jatsxml fetch failed for %s", jats_url, exc_info=True)

        # Step B: If published in a peer-reviewed journal, try Europe PMC for the journal DOI
        published_doi = _normalize_doi(latest.get("published"))
        if (
            published_doi
            and published_doi.startswith("10.")
            and published_doi.lower() != clean_doi.lower()
        ):
            epmc_result = EuropePmcXmlProvider(timeout=self.timeout, client=self._client).fetch(
                {"id": work.get("id"), "doi": published_doi},
                repo,
            )
            if epmc_result is not None:
                return epmc_result

        # Step C: Versioned .full.pdf URL fallback
        raw_version = str(latest.get("version") or "1").strip().lstrip("vV")
        version = raw_version if raw_version.isdigit() else "1"
        pdf_url = f"https://www.{matched_server}.org/content/{slash_safe_doi}v{version}.full.pdf"
        pdf_bytes = _download_pdf_bytes(
            pdf_url,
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


def _normalize_doi(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip()
    if not cleaned:
        return None
    cleaned = re.sub(r"^https?://(dx\.)?doi\.org/", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"^doi:\s*", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"^https?://(dx\.)?doi\.org/", "", cleaned, flags=re.IGNORECASE)
    cleaned = cleaned.strip()
    return cleaned or None


def _render_elsevier_blocks(elem: ET.Element, depth: int, blocks: list[str]) -> None:
    """Recursively render Elsevier <ce:sections>/<ce:section> XML into Markdown blocks."""
    for child in elem:
        tag = _local_tag(child.tag)
        if tag in _SKIP_SECTION_TAGS:
            continue

        if tag == "section":
            title_elem = next(
                (sub for sub in child if _local_tag(sub.tag) == "section-title"),
                None,
            )
            title_text = (
                _normalize_ws(_extract_inline_text(title_elem)) if title_elem is not None else ""
            )
            if title_text and _SKIP_HEADING_RE.match(title_text):
                continue
            if title_text:
                heading_level = min(6, max(2, depth))
                blocks.append(f"{'#' * heading_level} {title_text}")
            _render_elsevier_blocks(child, depth + 1, blocks)
        elif tag in {"para", "simple-para"}:
            para = _normalize_ws(_extract_inline_text(child))
            if para:
                blocks.append(para)
        elif tag == "list":
            for item in child:
                if _local_tag(item.tag) == "list-item":
                    item_text = _normalize_ws(_extract_inline_text(item))
                    if item_text:
                        blocks.append(f"- {item_text}")
        elif tag == "section-title":
            continue
        else:
            _render_elsevier_blocks(child, depth, blocks)


def parse_elsevier_xml_to_markdown(xml_text: str) -> str:
    """Parse Elsevier full-text-retrieval-response XML (or JATS fallback) into Markdown.

    Returns an empty string when the response lacks substantial body content beyond
    title/abstract (e.g., unentitled META_ABS responses containing only <coredata>).
    """
    if not xml_text or not xml_text.strip():
        return ""

    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        logger.warning("Failed to parse Elsevier XML", exc_info=True)
        return ""

    root_tag = _local_tag(root.tag)
    if root_tag != "full-text-retrieval-response":
        has_elsevier_markers = any(
            _local_tag(el.tag) in {"coredata", "originalText", "sections"} for el in root.iter()
        )
        if not has_elsevier_markers:
            return parse_jats_xml_to_markdown(xml_text)

    title_text = ""
    coredata = next((el for el in root.iter() if _local_tag(el.tag) == "coredata"), None)
    if coredata is not None:
        dc_title = next((el for el in coredata if _local_tag(el.tag) == "title"), None)
        if dc_title is not None:
            title_text = _normalize_ws(_extract_inline_text(dc_title))
    if not title_text:
        ce_title = next((el for el in root.iter() if _local_tag(el.tag) == "title"), None)
        if ce_title is not None:
            title_text = _normalize_ws(_extract_inline_text(ce_title))

    abstract_blocks: list[str] = []
    abstract_elems = [el for el in root.iter() if _local_tag(el.tag) == "abstract"]
    for ab in abstract_elems:
        ab_class = (ab.attrib.get("class") or "").lower()
        if ab_class == "graphical":
            continue
        _render_elsevier_blocks(ab, 3, abstract_blocks)
    if not abstract_blocks and coredata is not None:
        dc_desc = next((el for el in coredata if _local_tag(el.tag) == "description"), None)
        if dc_desc is not None:
            desc_text = _normalize_ws(_extract_inline_text(dc_desc))
            if desc_text:
                abstract_blocks.append(desc_text)

    body_blocks: list[str] = []
    sections_elem = next((el for el in root.iter() if _local_tag(el.tag) == "sections"), None)
    if sections_elem is not None:
        _render_elsevier_blocks(sections_elem, 2, body_blocks)
    else:
        body_elem = next((el for el in root.iter() if _local_tag(el.tag) == "body"), None)
        if body_elem is not None:
            _render_elsevier_blocks(body_elem, 2, body_blocks)

    if not body_blocks:
        rawtext_elem = next((el for el in root.iter() if _local_tag(el.tag) == "rawtext"), None)
        if rawtext_elem is not None:
            raw_text = "".join(rawtext_elem.itertext()).strip()
            if raw_text:
                for chunk in re.split(r"\n{2,}", raw_text):
                    normalized = _normalize_ws(chunk)
                    if normalized:
                        body_blocks.append(normalized)

    body_text = "\n\n".join(body_blocks).strip()
    if len(body_text) < _ELSEVIER_MIN_BODY_CHARS:
        return ""

    blocks: list[str] = []
    if title_text:
        blocks.append(f"# {title_text}")
    if abstract_blocks:
        blocks.append("## Abstract")
        blocks.extend(abstract_blocks)
    blocks.extend(body_blocks)
    return "\n\n".join(blocks).strip()


def _strip_disallowed_params(
    url: httpx.URL,
    scoped_params: dict[str, dict[str, str]] | None,
) -> httpx.URL:
    if not scoped_params or not url.query:
        return url
    host = (url.host or "").lower()
    disallowed: set[str] = set()
    for allowed_host, params in scoped_params.items():
        if host != allowed_host.lower():
            disallowed.update(params.keys())
    if not disallowed:
        return url
    pairs = [(k, v) for k, v in parse_qsl(url.query.decode("utf-8", errors="replace")) if k not in disallowed]
    if not pairs:
        return url.copy_with(query=b"")
    return url.copy_with(query=urlencode(pairs).encode("utf-8"))


def _fetch_with_scoped_redirects(
    url: str,
    *,
    headers: dict[str, str],
    scoped_headers: dict[str, dict[str, str]] | None = None,
    params: dict[str, str] | None = None,
    scoped_params: dict[str, dict[str, str]] | None = None,
    client: httpx.Client | None,
    timeout: float,
    max_bytes: int,
    max_hops: int = _MAX_REDIRECT_HOPS,
) -> tuple[str, str, bytes] | None:
    """GET a URL with manual redirect following that scopes credentials strictly to allowed hosts."""

    def _run(http_client: httpx.Client) -> tuple[str, str, bytes] | None:
        current_url = httpx.URL(url)
        if params:
            merged_pairs = list(
                parse_qsl(current_url.query.decode("utf-8", errors="replace"))
            )
            merged_pairs.extend(params.items())
            current_url = current_url.copy_with(query=urlencode(merged_pairs).encode("utf-8"))

        for hop in range(max_hops + 1):
            if current_url.scheme not in {"http", "https"} or not current_url.host:
                return None

            host = current_url.host.lower()
            req_headers = dict(headers)
            if scoped_headers:
                for allowed_host, host_hdrs in scoped_headers.items():
                    if host == allowed_host.lower():
                        req_headers.update(host_hdrs)

            req_url = _strip_disallowed_params(current_url, scoped_params)
            if scoped_params:
                existing_keys = {
                    k for k, _ in parse_qsl(req_url.query.decode("utf-8", errors="replace"))
                }
                extra_pairs: list[tuple[str, str]] = []
                for allowed_host, host_params in scoped_params.items():
                    if host == allowed_host.lower():
                        for pk, pv in host_params.items():
                            if pk not in existing_keys:
                                extra_pairs.append((pk, pv))
                if extra_pairs:
                    base_pairs = list(
                        parse_qsl(req_url.query.decode("utf-8", errors="replace"))
                    )
                    base_pairs.extend(extra_pairs)
                    req_url = req_url.copy_with(query=urlencode(base_pairs).encode("utf-8"))

            with http_client.stream(
                "GET",
                req_url,
                headers=req_headers,
                follow_redirects=False,
            ) as resp:
                if resp.status_code in {301, 302, 303, 307, 308}:
                    location = resp.headers.get("location")
                    if not location or hop >= max_hops:
                        return None
                    current_url = req_url.join(location)
                    continue

                if resp.status_code in _SKIP_STATUS_CODES or resp.status_code != 200:
                    logger.debug("Scoped fetch returned HTTP %s for %s", resp.status_code, req_url)
                    return None

                content_length = resp.headers.get("content-length")
                if content_length and content_length.isdigit() and int(content_length) > max_bytes:
                    logger.warning("Skipping response exceeding %d bytes at %s", max_bytes, req_url)
                    return None

                chunks: list[bytes] = []
                total = 0
                for chunk in resp.iter_bytes():
                    total += len(chunk)
                    if total > max_bytes:
                        logger.warning(
                            "Aborting response exceeding %d bytes at %s", max_bytes, req_url
                        )
                        return None
                    chunks.append(chunk)

                content_type = (resp.headers.get("content-type") or "").lower()
                return str(req_url), content_type, b"".join(chunks)

        return None

    try:
        if client is not None:
            return _run(client)
        with httpx.Client(timeout=timeout, follow_redirects=False) as owned_client:
            return _run(owned_client)
    except httpx.HTTPError:
        logger.warning("HTTP error during scoped fetch from %s", url, exc_info=True)
        return None


def _looks_like_html(content_type: str, data: bytes) -> bool:
    if "text/html" in content_type or "application/xhtml" in content_type:
        return True
    prefix = data[:256].lstrip().lower()
    return prefix.startswith((b"<!doctype html", b"<html"))


class BibsamInstitutionalProvider(FullTextProvider):
    """Fetches licensed full text via legitimate publisher TDM APIs and Chalmers VPN campus IP.

    Resolution order (strictly respecting publisher terms, rate limits, and host-scoped credentials):
      1. Elsevier ScienceDirect TDM API (PDF then full-body XML; rejects META_ABS responses).
      2. Wiley TDM API (PDF with Wiley-TDM-Client-Token).
      3. Springer Nature OpenAccess JATS API and campus-IP Springer/Nature direct PDFs.
      4. CrossRef TDM links and direct campus-IP DOI PDF content negotiation.
    """

    name = "bibsam_institutional"

    def __init__(
        self,
        enabled: bool = False,
        proxy_url: str | None = None,
        elsevier_api_key: str | None = None,
        elsevier_inst_token: str | None = None,
        wiley_tdm_token: str | None = None,
        springer_api_key: str | None = None,
        unpaywall_email: str | None = None,
        timeout: float = 45.0,
        max_bytes: int = MAX_PDF_BYTES,
        client: httpx.Client | None = None,
    ) -> None:
        self.enabled = enabled
        self.proxy_url = proxy_url
        self.elsevier_api_key = elsevier_api_key
        self.elsevier_inst_token = elsevier_inst_token
        self.wiley_tdm_token = wiley_tdm_token
        self.springer_api_key = springer_api_key
        self.unpaywall_email = unpaywall_email
        self.timeout = timeout
        self.max_bytes = max_bytes
        self._client = client

    def _user_agent(self) -> str:
        if self.unpaywall_email:
            return f"{USER_AGENT} (mailto:{self.unpaywall_email})"
        return USER_AGENT

    def _scoped_credentials(
        self,
    ) -> tuple[dict[str, dict[str, str]], dict[str, dict[str, str]]]:
        scoped_headers: dict[str, dict[str, str]] = {}
        scoped_params: dict[str, dict[str, str]] = {}
        if self.elsevier_api_key:
            elsevier_hdrs = {"X-ELS-APIKey": self.elsevier_api_key}
            if self.elsevier_inst_token:
                elsevier_hdrs["X-ELS-Insttoken"] = self.elsevier_inst_token
            scoped_headers["api.elsevier.com"] = elsevier_hdrs
        if self.wiley_tdm_token:
            scoped_headers["api.wiley.com"] = {"Wiley-TDM-Client-Token": self.wiley_tdm_token}
        if self.springer_api_key:
            scoped_params["api.springernature.com"] = {"api_key": self.springer_api_key}
        return scoped_headers, scoped_params

    def _pdf_result(self, data: bytes) -> FullTextResult:
        return FullTextResult(
            source="bibsam_institutional",
            text=extract_pdf_markdown(data),
            pdf_bytes=data,
            mime_type="application/pdf",
        )

    def _markdown_result(self, markdown: str) -> FullTextResult:
        return FullTextResult(
            source="bibsam_institutional",
            text=markdown,
            mime_type="text/markdown",
        )

    def _fetch_elsevier(
        self,
        doi: str,
        scoped_headers: dict[str, dict[str, str]],
        scoped_params: dict[str, dict[str, str]],
    ) -> FullTextResult | None:
        if not self.elsevier_api_key or not doi.lower().startswith("10.1016/"):
            return None

        encoded_doi = quote(doi, safe="")
        base_url = ELSEVIER_ARTICLE_URL.format(doi=encoded_doi)

        pdf_resp = _fetch_with_scoped_redirects(
            f"{base_url}?httpAccept=application/pdf&view=FULL",
            headers={"User-Agent": self._user_agent(), "Accept": "application/pdf"},
            scoped_headers=scoped_headers,
            scoped_params=scoped_params,
            client=self._client,
            timeout=self.timeout,
            max_bytes=self.max_bytes,
        )
        if pdf_resp is not None and is_valid_pdf(pdf_resp[2]):
            return self._pdf_result(pdf_resp[2])

        xml_resp = _fetch_with_scoped_redirects(
            f"{base_url}?httpAccept=text/xml&view=FULL",
            headers={"User-Agent": self._user_agent(), "Accept": "text/xml"},
            scoped_headers=scoped_headers,
            scoped_params=scoped_params,
            client=self._client,
            timeout=self.timeout,
            max_bytes=self.max_bytes,
        )
        if xml_resp is not None and not _looks_like_html(xml_resp[1], xml_resp[2]):
            markdown = parse_elsevier_xml_to_markdown(
                xml_resp[2].decode("utf-8", errors="replace")
            )
            if markdown:
                return self._markdown_result(markdown)
        return None

    def _fetch_wiley(
        self,
        doi: str,
        scoped_headers: dict[str, dict[str, str]],
        scoped_params: dict[str, dict[str, str]],
    ) -> FullTextResult | None:
        if not self.wiley_tdm_token or not doi.lower().startswith(_WILEY_DOI_PREFIXES):
            return None

        encoded_doi = quote(doi, safe="")
        url = WILEY_TDM_URL.format(doi=encoded_doi)
        resp = _fetch_with_scoped_redirects(
            url,
            headers={"User-Agent": self._user_agent(), "Accept": "application/pdf"},
            scoped_headers=scoped_headers,
            scoped_params=scoped_params,
            client=self._client,
            timeout=self.timeout,
            max_bytes=self.max_bytes,
        )
        if resp is not None and is_valid_pdf(resp[2]):
            return self._pdf_result(resp[2])
        return None

    def _fetch_springer(
        self,
        doi: str,
        scoped_headers: dict[str, dict[str, str]],
        scoped_params: dict[str, dict[str, str]],
    ) -> FullTextResult | None:
        doi_lower = doi.lower()
        if not doi_lower.startswith(_SPRINGER_DOI_PREFIXES):
            return None

        if self.springer_api_key:
            jats_resp = _fetch_with_scoped_redirects(
                SPRINGER_OPENACCESS_JATS_URL,
                params={"q": f"doi:{doi}"},
                headers={"User-Agent": self._user_agent(), "Accept": "application/xml,text/xml"},
                scoped_headers=scoped_headers,
                scoped_params=scoped_params,
                client=self._client,
                timeout=self.timeout,
                max_bytes=self.max_bytes,
            )
            if jats_resp is not None and not _looks_like_html(jats_resp[1], jats_resp[2]):
                markdown = parse_jats_xml_to_markdown(
                    jats_resp[2].decode("utf-8", errors="replace")
                )
                if markdown:
                    return self._markdown_result(markdown)

        pdf_url: str | None = None
        if doi_lower.startswith(("10.1007/", "10.1186/")):
            pdf_url = f"https://link.springer.com/content/pdf/{quote(doi, safe='/')}.pdf"
        elif doi_lower.startswith("10.1038/"):
            suffix = doi.split("/", 1)[1]
            if suffix:
                pdf_url = f"https://www.nature.com/articles/{quote(suffix, safe='')}.pdf"

        if pdf_url:
            pdf_bytes = _download_pdf_bytes(
                pdf_url,
                client=self._client,
                timeout=self.timeout,
                max_bytes=self.max_bytes,
            )
            if pdf_bytes:
                return self._pdf_result(pdf_bytes)
        return None

    def _resolve_crossref_links(self, doi: str) -> list[tuple[str, str]]:
        url = CROSSREF_WORKS_URL.format(doi=quote(doi, safe=""))
        resp = _fetch_with_scoped_redirects(
            url,
            headers={"User-Agent": self._user_agent(), "Accept": "application/json"},
            client=self._client,
            timeout=self.timeout,
            max_bytes=self.max_bytes,
        )
        if resp is None:
            return []
        try:
            payload = httpx.Response(200, content=resp[2]).json()
        except ValueError:
            logger.debug("CrossRef JSON decode failed for DOI %s", doi, exc_info=True)
            return []

        raw_links = payload.get("message", {}).get("link") or []
        links: list[tuple[str, str]] = []
        seen: set[str] = set()
        for entry in raw_links:
            if not isinstance(entry, dict):
                continue
            link_url = entry.get("URL")
            if not isinstance(link_url, str) or not link_url.startswith(("http://", "https://")):
                continue
            content_type = str(entry.get("content-type") or "").strip().lower()
            intended_app = str(entry.get("intended-application") or "").strip().lower()
            if (
                content_type not in _CROSSREF_ALLOWED_CONTENT_TYPES
                and intended_app not in _CROSSREF_ALLOWED_INTENDED_APPS
            ):
                continue
            if link_url not in seen:
                seen.add(link_url)
                links.append((link_url, content_type))
        return links

    def _fetch_crossref_and_doi(
        self,
        doi: str,
        scoped_headers: dict[str, dict[str, str]],
        scoped_params: dict[str, dict[str, str]],
    ) -> FullTextResult | None:
        for link_url, declared_ct in self._resolve_crossref_links(doi):
            resp = _fetch_with_scoped_redirects(
                link_url,
                headers={
                    "User-Agent": self._user_agent(),
                    "Accept": "application/pdf,text/xml,application/xml;q=0.9,*/*;q=0.1",
                },
                scoped_headers=scoped_headers,
                scoped_params=scoped_params,
                client=self._client,
                timeout=self.timeout,
                max_bytes=self.max_bytes,
            )
            if resp is None:
                continue
            _, content_type, data = resp
            if is_valid_pdf(data):
                return self._pdf_result(data)
            if _looks_like_html(content_type, data):
                continue
            if "xml" in content_type or "xml" in declared_ct or data.lstrip().startswith(b"<"):
                markdown = parse_elsevier_xml_to_markdown(data.decode("utf-8", errors="replace"))
                if markdown:
                    return self._markdown_result(markdown)

        doi_url = DOI_RESOLVE_URL.format(doi=quote(doi, safe="/"))
        doi_resp = _fetch_with_scoped_redirects(
            doi_url,
            headers={"User-Agent": self._user_agent(), "Accept": "application/pdf"},
            client=self._client,
            timeout=self.timeout,
            max_bytes=self.max_bytes,
        )
        if doi_resp is not None and is_valid_pdf(doi_resp[2]):
            return self._pdf_result(doi_resp[2])
        return None

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        if not self.enabled:
            return None

        doi = _normalize_doi(work.get("doi"))
        if not doi:
            return None

        scoped_headers, scoped_params = self._scoped_credentials()

        for fetcher in (
            self._fetch_elsevier,
            self._fetch_wiley,
            self._fetch_springer,
            self._fetch_crossref_and_doi,
        ):
            result = fetcher(doi, scoped_headers, scoped_params)
            if result is not None:
                return result
        return None
