import asyncio
import time
from datetime import date
from typing import Any

import httpx

from app.config import Settings
from app.models import Author, NormalizedWork
from app.sources.dedup import (
    compute_title_fingerprint,
    normalize_arxiv_id,
    normalize_doi,
    normalize_pmid,
    normalize_s2_id,
)

S2_RECS_URL = "https://api.semanticscholar.org/recommendations/v1/papers/"
S2_GRAPH_URL = "https://api.semanticscholar.org/graph/v1/paper"

_S2_PAPER_FIELDS = (
    "paperId,externalIds,title,abstract,authors,venue,publicationDate,year,"
    "openAccessPdf,citationCount,influentialCitationCount"
)
_S2_CITATION_FIELDS = ",".join(f"citingPaper.{f}" for f in _S2_PAPER_FIELDS.split(","))


def to_s2_identifier(work: dict[str, Any]) -> str | None:
    """Convert a canonical work row dict into a Semantic Scholar lookup identifier."""
    if work.get("s2_paper_id"):
        return str(work["s2_paper_id"])
    if work.get("doi"):
        return f"DOI:{normalize_doi(str(work['doi']))}"
    if work.get("arxiv_id"):
        return f"ARXIV:{normalize_arxiv_id(str(work['arxiv_id']))}"
    if work.get("pmid"):
        return f"PMID:{normalize_pmid(str(work['pmid']))}"
    return None


def _parse_date(raw: str | None, year: int | None = None) -> date | None:
    if raw:
        try:
            return date.fromisoformat(raw[:10])
        except ValueError:
            pass
    if isinstance(year, int) and 1800 <= year <= 2100:
        return date(year, 1, 1)
    return None


def normalize_s2_paper(
    item: dict[str, Any],
    discovery_channel: str = "s2_recommendations",
) -> NormalizedWork | None:
    """Normalize a Semantic Scholar paper JSON object into a NormalizedWork."""
    title = (item.get("title") or "").strip()
    if not title:
        return None

    external_ids = item.get("externalIds") or {}
    authors: list[Author] = []
    for author_obj in item.get("authors") or []:
        name = (author_obj.get("name") or "").strip()
        if name:
            authors.append(Author(name=name))

    oa_pdf = item.get("openAccessPdf") or {}
    oa_url = oa_pdf.get("url") if isinstance(oa_pdf, dict) else None

    metadata: dict[str, Any] = {
        "citation_count": item.get("citationCount", 0) or 0,
        "influential_citation_count": item.get("influentialCitationCount", 0) or 0,
    }
    if external_ids.get("CorpusId"):
        metadata["s2_corpus_id"] = external_ids["CorpusId"]

    return NormalizedWork(
        title=title,
        abstract=item.get("abstract") or None,
        authors=authors,
        venue=item.get("venue") or None,
        published_at=_parse_date(item.get("publicationDate"), item.get("year")),
        doi=normalize_doi(external_ids.get("DOI")),
        arxiv_id=normalize_arxiv_id(external_ids.get("ArXiv")),
        pmid=normalize_pmid(external_ids.get("PubMed")),
        s2_paper_id=normalize_s2_id(item.get("paperId")),
        oa_url=oa_url,
        title_fingerprint=compute_title_fingerprint(title),
        metadata=metadata,
        discovery_channel=discovery_channel,
    )


class SemanticScholarClient:
    """Async client for Semantic Scholar Recommendations and Graph citations APIs.

    Enforces a minimum interval between requests (default 1.0 s) to respect rate limits.
    """

    def __init__(
        self,
        settings: Settings,
        client: httpx.AsyncClient | None = None,
        min_interval_seconds: float = 1.0,
    ) -> None:
        self.settings = settings
        self._client = client
        self._min_interval = min_interval_seconds
        self._lock = asyncio.Lock()
        self._last_request_ts = 0.0

    def _headers(self) -> dict[str, str]:
        headers = {"Accept": "application/json"}
        if self.settings.semantic_scholar_api_key:
            headers["x-api-key"] = self.settings.semantic_scholar_api_key
        return headers

    async def _throttle(self) -> None:
        if self._min_interval <= 0:
            return
        async with self._lock:
            now = time.monotonic()
            elapsed = now - self._last_request_ts
            wait = self._min_interval - elapsed
            if wait > 0:
                await asyncio.sleep(wait)
            self._last_request_ts = time.monotonic()

    async def _request(
        self,
        method: str,
        url: str,
        *,
        params: dict[str, Any] | None = None,
        json_body: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        await self._throttle()
        if self._client is not None:
            resp = await self._client.request(
                method,
                url,
                params=params,
                json=json_body,
                headers=self._headers(),
                timeout=30.0,
            )
            resp.raise_for_status()
            return resp.json()
        async with httpx.AsyncClient() as client:
            resp = await client.request(
                method,
                url,
                params=params,
                json=json_body,
                headers=self._headers(),
                timeout=30.0,
            )
            resp.raise_for_status()
            return resp.json()

    async def get_recommendations(
        self,
        positive_paper_ids: list[str],
        negative_paper_ids: list[str] | None = None,
        limit: int = 25,
    ) -> list[NormalizedWork]:
        """Fetch recommended papers from positive and negative example paper IDs."""
        pos = [pid.strip() for pid in positive_paper_ids if pid and pid.strip()]
        if not pos:
            return []
        neg = [pid.strip() for pid in (negative_paper_ids or []) if pid and pid.strip()]
        body: dict[str, Any] = {"positivePaperIds": pos[:100]}
        if neg:
            body["negativePaperIds"] = neg[:100]
        params = {
            "fields": _S2_PAPER_FIELDS,
            "limit": min(max(limit, 1), 100),
        }
        payload = await self._request("POST", S2_RECS_URL, params=params, json_body=body)
        results: list[NormalizedWork] = []
        for item in payload.get("recommendedPapers") or []:
            work = normalize_s2_paper(item, discovery_channel="s2_recommendations")
            if work:
                results.append(work)
        return results

    async def get_citations(
        self,
        paper_id: str,
        limit: int = 25,
        from_date: date | None = None,
    ) -> list[NormalizedWork]:
        """Fetch papers citing the given paper ID."""
        if not paper_id or not paper_id.strip():
            return []
        url = f"{S2_GRAPH_URL}/{paper_id.strip()}/citations"
        params = {
            "fields": _S2_CITATION_FIELDS,
            "limit": min(max(limit, 1), 100),
        }
        payload = await self._request("GET", url, params=params)
        results: list[NormalizedWork] = []
        for entry in payload.get("data") or []:
            citing = entry.get("citingPaper")
            if not isinstance(citing, dict):
                continue
            work = normalize_s2_paper(citing, discovery_channel="s2_citations")
            if not work:
                continue
            if from_date and work.published_at and work.published_at < from_date:
                continue
            results.append(work)
        return results
