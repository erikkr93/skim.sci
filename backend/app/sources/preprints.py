import re
import xml.etree.ElementTree as ET
from collections.abc import Callable
from datetime import date
from typing import Any, Literal

import httpx

from app.config import Settings
from app.models import Author, NormalizedWork
from app.sources.dedup import (
    compute_title_fingerprint,
    normalize_arxiv_id,
    normalize_doi,
    normalize_pmid,
)

ARXIV_API_URL = "https://export.arxiv.org/api/query"
BIORXIV_API_URL = "https://api.biorxiv.org/details"
EPMC_SEARCH_URL = "https://www.ebi.ac.uk/europepmc/webservices/rest/search"

_ATOM_NS = {"atom": "http://www.w3.org/2005/Atom", "arxiv": "http://arxiv.org/schemas/atom"}
_WS_RE = re.compile(r"\s+")


def _clean_text(raw: str | None) -> str:
    if not raw:
        return ""
    return _WS_RE.sub(" ", raw).strip()


def _parse_iso_date(raw: str | None) -> date | None:
    if not raw:
        return None
    try:
        return date.fromisoformat(raw[:10])
    except ValueError:
        return None


def parse_arxiv_feed(
    xml_text: str,
    from_date: date | None = None,
    discovery_channel: str = "arxiv_search",
) -> list[NormalizedWork]:
    """Parse an arXiv Atom XML response into NormalizedWork instances."""
    if not xml_text.strip():
        return []
    root = ET.fromstring(xml_text)
    works: list[NormalizedWork] = []
    for entry in root.findall("atom:entry", _ATOM_NS):
        entry_id = _clean_text(entry.findtext("atom:id", default="", namespaces=_ATOM_NS))
        title = _clean_text(entry.findtext("atom:title", default="", namespaces=_ATOM_NS))
        if not title:
            continue

        published_raw = _clean_text(
            entry.findtext("atom:published", default="", namespaces=_ATOM_NS)
        )
        updated_raw = _clean_text(entry.findtext("atom:updated", default="", namespaces=_ATOM_NS))
        published_at = _parse_iso_date(published_raw) or _parse_iso_date(updated_raw)
        if from_date and published_at and published_at < from_date:
            continue

        summary = _clean_text(entry.findtext("atom:summary", default="", namespaces=_ATOM_NS))
        arxiv_id = normalize_arxiv_id(entry_id)
        doi = normalize_doi(entry.findtext("arxiv:doi", default="", namespaces=_ATOM_NS))

        authors: list[Author] = []
        for author_el in entry.findall("atom:author", _ATOM_NS):
            name = _clean_text(author_el.findtext("atom:name", default="", namespaces=_ATOM_NS))
            if name:
                affiliation = _clean_text(
                    author_el.findtext("arxiv:affiliation", default="", namespaces=_ATOM_NS)
                )
                authors.append(Author(name=name, affiliation=affiliation or None))

        pdf_url: str | None = None
        for link_el in entry.findall("atom:link", _ATOM_NS):
            if (
                link_el.attrib.get("title") == "pdf"
                or link_el.attrib.get("type") == "application/pdf"
            ):
                pdf_url = link_el.attrib.get("href")
                break
        if not pdf_url and arxiv_id:
            pdf_url = f"https://arxiv.org/pdf/{arxiv_id}.pdf"

        categories = [
            cat.attrib["term"]
            for cat in entry.findall("atom:category", _ATOM_NS)
            if cat.attrib.get("term")
        ]
        primary_cat_el = entry.find("arxiv:primary_category", _ATOM_NS)
        primary_cat = primary_cat_el.attrib.get("term") if primary_cat_el is not None else None

        works.append(
            NormalizedWork(
                title=title,
                abstract=summary or None,
                authors=authors,
                venue="arXiv",
                published_at=published_at,
                doi=doi,
                arxiv_id=arxiv_id,
                oa_url=pdf_url,
                title_fingerprint=compute_title_fingerprint(title),
                metadata={
                    "categories": categories,
                    "primary_category": primary_cat,
                    "source": "arxiv",
                },
                discovery_channel=discovery_channel,
            )
        )
    return works


class ArxivClient:
    """Async client for the arXiv Atom API."""

    def __init__(
        self,
        settings: Settings | None = None,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self.settings = settings
        self._client = client

    async def search(
        self,
        queries: list[str],
        categories: list[str] | None = None,
        from_date: date | None = None,
        max_results: int = 25,
        *,
        sort_by: str = "submittedDate",
        max_pages: int = 1,
        is_seen: Callable[[NormalizedWork], bool] | None = None,
        target_new: int | None = None,
    ) -> list[NormalizedWork]:
        """Search arXiv using query terms and optional category filters."""
        clauses: list[str] = []
        clean_queries = [q.strip() for q in queries if q.strip()]
        if clean_queries:
            q_parts = [f'all:"{q}"' if " " in q else f"all:{q}" for q in clean_queries[:3]]
            clauses.append(f"({' OR '.join(q_parts)})")
        clean_cats = [c.strip() for c in (categories or []) if c.strip()]
        if clean_cats:
            cat_parts = [f"cat:{c}" for c in clean_cats[:5]]
            clauses.append(f"({' OR '.join(cat_parts)})")
        if not clauses:
            return []

        search_query = " AND ".join(clauses)
        page_size = min(max(max_results, 1), 100)
        results: list[NormalizedWork] = []
        new_count = 0

        for page_idx in range(max(1, max_pages)):
            params: dict[str, Any] = {
                "search_query": search_query,
                "sortBy": sort_by,
                "sortOrder": "descending",
                "max_results": page_size,
            }
            if page_idx > 0:
                params["start"] = page_idx * page_size
            if self._client is not None:
                resp = await self._client.get(ARXIV_API_URL, params=params, timeout=30.0)
                resp.raise_for_status()
                xml_text = resp.text
            else:
                async with httpx.AsyncClient() as client:
                    resp = await client.get(ARXIV_API_URL, params=params, timeout=30.0)
                    resp.raise_for_status()
                    xml_text = resp.text

            raw_entry_count = (
                len(ET.fromstring(xml_text).findall("atom:entry", _ATOM_NS))
                if xml_text.strip()
                else 0
            )
            if raw_entry_count == 0:
                break

            parsed = parse_arxiv_feed(xml_text, from_date=from_date)
            for work in parsed:
                results.append(work)
                if is_seen is None or not is_seen(work):
                    new_count += 1

            if raw_entry_count < page_size:
                break
            if sort_by == "submittedDate" and not parsed:
                break
            if target_new is not None and new_count >= target_new:
                break

        return results

    async def get_arxiv_by_id(self, arxiv_id: str) -> NormalizedWork | None:
        """Fetch a single arXiv work by its canonical arXiv identifier."""
        clean_id = normalize_arxiv_id(arxiv_id)
        if not clean_id:
            return None
        params = {"id_list": clean_id}
        if self._client is not None:
            resp = await self._client.get(ARXIV_API_URL, params=params, timeout=30.0)
            resp.raise_for_status()
            xml_text = resp.text
        else:
            async with httpx.AsyncClient() as client:
                resp = await client.get(ARXIV_API_URL, params=params, timeout=30.0)
                resp.raise_for_status()
                xml_text = resp.text
        works = parse_arxiv_feed(xml_text, discovery_channel="seed")
        for work in works:
            if work.arxiv_id == clean_id:
                return work
        return None


def normalize_biorxiv_item(
    item: dict[str, Any],
    server: str = "biorxiv",
    discovery_channel: str | None = None,
) -> NormalizedWork | None:
    """Normalize a bioRxiv or medRxiv API collection entry."""
    title = _clean_text(item.get("title"))
    if not title:
        return None
    doi = normalize_doi(item.get("doi"))
    authors_raw = item.get("authors") or ""
    authors = [
        Author(name=name.strip())
        for name in str(authors_raw).split(";")
        if name.strip()
    ]
    version = item.get("version") or "1"
    oa_url = f"https://www.{server}.org/content/{doi}v{version}.full.pdf" if doi else None
    channel = discovery_channel or f"{server}_search"
    return NormalizedWork(
        title=title,
        abstract=_clean_text(item.get("abstract")) or None,
        authors=authors,
        venue=server,
        published_at=_parse_iso_date(item.get("date")),
        doi=doi,
        oa_url=oa_url,
        title_fingerprint=compute_title_fingerprint(title),
        metadata={
            "category": item.get("category"),
            "server": server,
            "version": str(version),
            "license": item.get("license"),
        },
        discovery_channel=channel,
    )


class BioRxivClient:
    """Async client for bioRxiv / medRxiv content detail API."""

    def __init__(
        self,
        settings: Settings | None = None,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self.settings = settings
        self._client = client

    async def _fetch_page(
        self,
        server: str,
        from_date: date,
        to_date: date,
        cursor: int,
    ) -> dict[str, Any]:
        url = f"{BIORXIV_API_URL}/{server}/{from_date.isoformat()}/{to_date.isoformat()}/{cursor}"
        if self._client is not None:
            resp = await self._client.get(url, timeout=30.0)
            resp.raise_for_status()
            return resp.json()
        async with httpx.AsyncClient() as client:
            resp = await client.get(url, timeout=30.0)
            resp.raise_for_status()
            return resp.json()

    async def search(
        self,
        server: Literal["biorxiv", "medrxiv"],
        from_date: date,
        to_date: date,
        categories: list[str] | None = None,
        keywords: list[str] | None = None,
        max_pages: int = 3,
    ) -> list[NormalizedWork]:
        """Fetch bioRxiv/medRxiv preprints in date range filtered by category or keywords."""
        cat_set = {c.strip().lower() for c in (categories or []) if c.strip()}
        kw_list = [k.strip().lower() for k in (keywords or []) if k.strip()]

        results: list[NormalizedWork] = []
        cursor = 0
        for _ in range(max_pages):
            payload = await self._fetch_page(server, from_date, to_date, cursor)
            collection = payload.get("collection") or []
            if not collection:
                break
            for item in collection:
                item_cat = str(item.get("category") or "").strip().lower()
                text_blob = f"{item.get('title', '')} {item.get('abstract', '')}".lower()
                if cat_set and item_cat not in cat_set:
                    if not (kw_list and any(kw in text_blob for kw in kw_list)):
                        continue
                elif kw_list and not any(kw in text_blob for kw in kw_list):
                    continue
                work = normalize_biorxiv_item(item, server=server)
                if work:
                    results.append(work)
            cursor += len(collection)
            messages = payload.get("messages") or []
            total = int(messages[0].get("total", 0)) if messages else 0
            if total and cursor >= total:
                break
        return results


def normalize_epmc_item(
    item: dict[str, Any],
    discovery_channel: str = "europe_pmc_search",
) -> NormalizedWork | None:
    """Normalize a Europe PMC REST search result item."""
    title = _clean_text(item.get("title")).rstrip(".")
    if not title:
        return None

    authors: list[Author] = []
    author_list = (item.get("authorList") or {}).get("author") or []
    for author_obj in author_list:
        full_name = _clean_text(author_obj.get("fullName"))
        if not full_name:
            first = _clean_text(author_obj.get("firstName"))
            last = _clean_text(author_obj.get("lastName"))
            full_name = f"{first} {last}".strip()
        if full_name:
            affiliation = _clean_text(author_obj.get("affiliation")) or None
            authors.append(Author(name=full_name, affiliation=affiliation))
    if not authors and item.get("authorString"):
        authors = [
            Author(name=part.strip())
            for part in str(item["authorString"]).split(",")
            if part.strip()
        ]

    oa_url: str | None = None
    fulltext_urls = (item.get("fullTextUrlList") or {}).get("fullTextUrl") or []
    for url_obj in fulltext_urls:
        if str(url_obj.get("documentStyle") or "").lower() == "pdf" and url_obj.get("url"):
            oa_url = url_obj["url"]
            break
    if not oa_url:
        for url_obj in fulltext_urls:
            if str(url_obj.get("availabilityCode") or "").upper() == "OA" and url_obj.get("url"):
                oa_url = url_obj["url"]
                break

    pmcid = item.get("pmcid")
    epmc_id = item.get("id")
    source_code = str(item.get("source") or "").upper()
    in_epmc = str(item.get("inEPMC") or "").upper() == "Y"
    metadata: dict[str, Any] = {
        "pmcid": pmcid,
        "epmc_id": epmc_id,
        "is_oa": str(item.get("isOpenAccess") or "").upper() == "Y",
        "source": item.get("source"),
        "cited_by_count": int(item.get("citedByCount") or 0),
        "has_fulltext_xml": bool(
            in_epmc and (pmcid or (source_code == "PPR" and bool(epmc_id)))
        ),
    }

    return NormalizedWork(
        title=title,
        abstract=_clean_text(item.get("abstractText")) or None,
        authors=authors,
        venue=item.get("journalTitle") or (item.get("bookOrReportDetails") or {}).get("publisher"),
        published_at=_parse_iso_date(item.get("firstPublicationDate")),
        doi=normalize_doi(item.get("doi")),
        pmid=normalize_pmid(item.get("pmid")),
        oa_url=oa_url,
        title_fingerprint=compute_title_fingerprint(title),
        metadata=metadata,
        discovery_channel=discovery_channel,
    )


class EuropePMCClient:
    """Async client for Europe PMC REST search."""

    def __init__(
        self,
        settings: Settings | None = None,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self.settings = settings
        self._client = client

    async def search(
        self,
        query: str,
        from_date: date,
        page_size: int = 25,
        *,
        sort_by: str = "date",
        max_pages: int = 1,
        is_seen: Callable[[NormalizedWork], bool] | None = None,
        target_new: int | None = None,
    ) -> list[NormalizedWork]:
        """Search Europe PMC works first published on or after from_date."""
        if not query.strip():
            return []
        today = date.today().isoformat()
        full_query = f"({query.strip()}) AND FIRST_PDATE:[{from_date.isoformat()} TO {today}]"
        effective_page_size = min(max(page_size, 1), 100)
        total_pages = max(1, max_pages)
        use_cursor = total_pages > 1
        cursor_mark = "*"
        results: list[NormalizedWork] = []
        new_count = 0

        for _ in range(total_pages):
            params: dict[str, Any] = {
                "query": full_query,
                "format": "json",
                "resultType": "core",
                "pageSize": effective_page_size,
            }
            if sort_by == "date":
                params["sort"] = "P_PDATE_D desc"
            if use_cursor:
                params["cursorMark"] = cursor_mark

            if self._client is not None:
                resp = await self._client.get(EPMC_SEARCH_URL, params=params, timeout=30.0)
                resp.raise_for_status()
                payload = resp.json()
            else:
                async with httpx.AsyncClient() as client:
                    resp = await client.get(EPMC_SEARCH_URL, params=params, timeout=30.0)
                    resp.raise_for_status()
                    payload = resp.json()

            items = (payload.get("resultList") or {}).get("result") or []
            if not items:
                break
            for item in items:
                work = normalize_epmc_item(item, discovery_channel="europe_pmc_search")
                if work:
                    results.append(work)
                    if is_seen is None or not is_seen(work):
                        new_count += 1

            if len(items) < effective_page_size:
                break
            if target_new is not None and new_count >= target_new:
                break
            if use_cursor:
                next_cursor = payload.get("nextCursorMark")
                if not next_cursor or next_cursor == cursor_mark:
                    break
                cursor_mark = next_cursor

        return results
