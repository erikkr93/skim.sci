import logging
import re
from collections.abc import Callable
from datetime import date
from typing import Any

import httpx

from app.config import Settings
from app.models import Author, NormalizedWork
from app.sources.dedup import (
    compute_title_fingerprint,
    normalize_arxiv_id,
    normalize_doi,
    normalize_openalex_id,
    normalize_pmid,
)

logger = logging.getLogger(__name__)

OPENALEX_BASE_URL = "https://api.openalex.org/works"
_ARXIV_LANDING_RE = re.compile(r"arxiv\.org/(?:abs|pdf)/([^\s?#]+)", re.IGNORECASE)


def reconstruct_abstract(inverted_index: dict[str, list[int]] | None) -> str | None:
    """Reconstruct plain-text abstract from an OpenAlex inverted index."""
    if not inverted_index:
        return None
    position_map: dict[int, str] = {}
    max_pos = -1
    for token, positions in inverted_index.items():
        for pos in positions:
            if isinstance(pos, int) and pos >= 0:
                position_map[pos] = token
                max_pos = max(max_pos, pos)
    if not position_map:
        return None
    words = [position_map[i] for i in range(max_pos + 1) if i in position_map]
    text = " ".join(words).strip()
    return text or None


def _extract_arxiv_id(item: dict[str, Any]) -> str | None:
    ids = item.get("ids") or {}
    if ids.get("arxiv"):
        return normalize_arxiv_id(str(ids["arxiv"]))
    locations = list(item.get("locations") or [])
    primary = item.get("primary_location")
    if primary:
        locations.insert(0, primary)
    for loc in locations:
        if not isinstance(loc, dict):
            continue
        for field in ("landing_page_url", "pdf_url"):
            url = loc.get(field)
            if isinstance(url, str):
                match = _ARXIV_LANDING_RE.search(url)
                if match:
                    return normalize_arxiv_id(match.group(1))
    return None


def _parse_date(raw: str | None) -> date | None:
    if not raw:
        return None
    try:
        return date.fromisoformat(raw[:10])
    except ValueError:
        return None


def normalize_openalex_work(
    item: dict[str, Any],
    discovery_channel: str = "openalex_search",
) -> NormalizedWork | None:
    """Convert an OpenAlex work JSON record into a NormalizedWork."""
    title = (item.get("display_name") or item.get("title") or "").strip()
    if not title:
        return None

    ids = item.get("ids") or {}
    authors: list[Author] = []
    for authorship in item.get("authorships") or []:
        author_obj = authorship.get("author") or {}
        name = (author_obj.get("display_name") or "").strip()
        if not name:
            continue
        institutions = authorship.get("institutions") or []
        affiliation = institutions[0].get("display_name") if institutions else None
        orcid = author_obj.get("orcid")
        authors.append(Author(name=name, affiliation=affiliation, orcid=orcid))

    primary_location = item.get("primary_location") or {}
    source = primary_location.get("source") or {}
    venue = source.get("display_name")

    best_oa = item.get("best_oa_location") or {}
    open_access = item.get("open_access") or {}
    oa_url = best_oa.get("pdf_url") or open_access.get("oa_url") or best_oa.get("landing_page_url")

    topics = [t.get("display_name") for t in (item.get("topics") or []) if t.get("display_name")]
    concepts = [
        c.get("display_name") for c in (item.get("concepts") or []) if c.get("display_name")
    ]
    metadata: dict[str, Any] = {
        "cited_by_count": item.get("cited_by_count", 0),
        "is_oa": bool(open_access.get("is_oa")),
        "oa_status": open_access.get("oa_status"),
        "referenced_works_count": len(item.get("referenced_works") or []),
    }
    if topics:
        metadata["topics"] = topics[:8]
    if concepts:
        metadata["concepts"] = concepts[:8]

    return NormalizedWork(
        title=title,
        abstract=reconstruct_abstract(item.get("abstract_inverted_index")),
        authors=authors,
        venue=venue,
        published_at=_parse_date(item.get("publication_date")),
        doi=normalize_doi(item.get("doi") or ids.get("doi")),
        arxiv_id=_extract_arxiv_id(item),
        pmid=normalize_pmid(ids.get("pmid")),
        openalex_id=normalize_openalex_id(item.get("id") or ids.get("openalex")),
        oa_url=oa_url,
        title_fingerprint=compute_title_fingerprint(title),
        metadata=metadata,
        discovery_channel=discovery_channel,
    )


class OpenAlexClient:
    """Async client for OpenAlex search and citation expansion."""

    def __init__(self, settings: Settings, client: httpx.AsyncClient | None = None) -> None:
        self.settings = settings
        self._client = client

    def _base_params(self) -> dict[str, Any]:
        params: dict[str, Any] = {}
        if self.settings.openalex_email:
            params["mailto"] = self.settings.openalex_email
        if self.settings.openalex_api_key:
            params["api_key"] = self.settings.openalex_api_key
        return params

    async def _get(self, params: dict[str, Any]) -> dict[str, Any]:
        merged = {**self._base_params(), **params}
        if self._client is not None:
            resp = await self._client.get(OPENALEX_BASE_URL, params=merged, timeout=30.0)
            resp.raise_for_status()
            return resp.json()
        async with httpx.AsyncClient() as client:
            resp = await client.get(OPENALEX_BASE_URL, params=merged, timeout=30.0)
            resp.raise_for_status()
            return resp.json()

    async def search_works(
        self,
        query: str,
        from_date: date,
        per_page: int = 25,
        *,
        sort: str = "publication_date:desc",
        max_pages: int = 1,
        is_seen: Callable[[NormalizedWork], bool] | None = None,
        target_new: int | None = None,
    ) -> list[NormalizedWork]:
        """Search OpenAlex works published on or after from_date."""
        if not query.strip():
            return []
        effective_per_page = min(max(per_page, 1), 100)
        results: list[NormalizedWork] = []
        new_count = 0
        for page in range(1, max(1, max_pages) + 1):
            params: dict[str, Any] = {
                "search": query.strip(),
                "filter": f"from_publication_date:{from_date.isoformat()},type:article|preprint",
                "sort": sort,
                "per-page": effective_per_page,
            }
            if page > 1:
                params["page"] = page
            payload = await self._get(params)
            raw_results = payload.get("results") or []
            if not raw_results:
                break
            for item in raw_results:
                work = normalize_openalex_work(item, discovery_channel="openalex_search")
                if work:
                    results.append(work)
                    if is_seen is None or not is_seen(work):
                        new_count += 1
            if len(raw_results) < effective_per_page:
                break
            if target_new is not None and new_count >= target_new:
                break
        return results

    async def get_citing_works(
        self,
        openalex_ids: list[str],
        from_date: date,
        per_page: int = 25,
        *,
        sort: str = "publication_date:desc",
        max_pages: int = 1,
        is_seen: Callable[[NormalizedWork], bool] | None = None,
        target_new: int | None = None,
    ) -> list[NormalizedWork]:
        """Fetch recent works citing any of the given OpenAlex work IDs."""
        clean_ids = [oid for raw in openalex_ids if (oid := normalize_openalex_id(raw))]
        if not clean_ids:
            return []

        effective_per_page = min(max(per_page, 1), 100)
        results: list[NormalizedWork] = []
        batch_size = 50
        for start in range(0, len(clean_ids), batch_size):
            batch = clean_ids[start : start + batch_size]
            cites_filter = "|".join(batch)
            new_count = 0
            for page in range(1, max(1, max_pages) + 1):
                params: dict[str, Any] = {
                    "filter": f"cites:{cites_filter},from_publication_date:{from_date.isoformat()}",
                    "sort": sort,
                    "per-page": effective_per_page,
                }
                if page > 1:
                    params["page"] = page
                payload = await self._get(params)
                raw_results = payload.get("results") or []
                if not raw_results:
                    break
                for item in raw_results:
                    work = normalize_openalex_work(item, discovery_channel="openalex_citations")
                    if work:
                        results.append(work)
                        if is_seen is None or not is_seen(work):
                            new_count += 1
                if len(raw_results) < effective_per_page:
                    break
                if target_new is not None and new_count >= target_new:
                    break
        return results

    async def get_work_by_doi(self, doi: str) -> NormalizedWork | None:
        """Fetch a single OpenAlex work by DOI (free single-entity lookup)."""
        clean_doi = normalize_doi(doi)
        if not clean_doi:
            return None
        url = f"{OPENALEX_BASE_URL}/https://doi.org/{clean_doi}"
        params = self._base_params()
        if self._client is not None:
            resp = await self._client.get(url, params=params, timeout=30.0)
        else:
            async with httpx.AsyncClient() as client:
                resp = await client.get(url, params=params, timeout=30.0)
        if resp.status_code == 404:
            return None
        resp.raise_for_status()
        payload = resp.json()
        if not isinstance(payload, dict) or not payload:
            return None
        return normalize_openalex_work(payload, discovery_channel="seed")
