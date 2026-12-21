import asyncio
import concurrent.futures
import hashlib
import logging
import math
from datetime import UTC, date, datetime, timedelta
from typing import Any

from app.config import Settings
from app.db import SkimRepository, parse_vector
from app.gemini_client import GeminiClient
from app.models import Author, NormalizedWork
from app.sources.dedup import (
    compute_title_fingerprint,
    deduplicate_works,
    normalize_arxiv_id,
    normalize_doi,
    normalize_openalex_id,
    normalize_pmid,
    normalize_s2_id,
)
from app.sources.openalex import OpenAlexClient
from app.sources.preprints import ArxivClient, BioRxivClient, EuropePMCClient
from app.sources.semantic_scholar import SemanticScholarClient, to_s2_identifier

logger = logging.getLogger(__name__)

AUTO_DECLINE_EXCLUDE_REASON = "auto_declined_low_match"


def _normalize_auto_decline_threshold(value: Any) -> float | None:
    if value is None or isinstance(value, bool):
        return None
    try:
        parsed = float(value)
    except (TypeError, ValueError):
        return None
    if not math.isfinite(parsed) or parsed <= 0.0:
        return None
    return min(1.0, parsed)


def _l2_normalize(vec: list[float]) -> list[float] | None:
    norm = math.sqrt(sum(v * v for v in vec))
    if norm == 0.0:
        return None
    return [v / norm for v in vec]


def _mean_vector(vectors: list[list[float]], dim: int) -> list[float] | None:
    valid = [v for v in vectors if len(v) == dim]
    if not valid:
        return None
    acc = [0.0] * dim
    for vec in valid:
        for i in range(dim):
            acc[i] += vec[i]
    count = float(len(valid))
    return [v / count for v in acc]


def _cosine_similarity(a: list[float] | None, b: list[float] | None) -> float:
    if not a or not b or len(a) != len(b):
        return 0.0
    dot = sum(x * y for x, y in zip(a, b, strict=True))
    norm_a = math.sqrt(sum(x * x for x in a))
    norm_b = math.sqrt(sum(y * y for y in b))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return dot / (norm_a * norm_b)


def compute_preference_embedding(
    area_embedding: list[float] | None,
    included_embeddings: list[list[float]],
    excluded_embeddings: list[list[float]],
    seed_embeddings: list[list[float]] | None = None,
) -> list[float] | None:
    """Compute L2-normalized weighted centroid: area + 2*seeds + included - 0.5*excluded."""
    seeds = seed_embeddings or []
    dim = 0
    if area_embedding:
        dim = len(area_embedding)
    elif seeds:
        dim = len(seeds[0])
    elif included_embeddings:
        dim = len(included_embeddings[0])
    elif excluded_embeddings:
        dim = len(excluded_embeddings[0])
    if dim == 0:
        return None

    combined = [0.0] * dim
    if area_embedding and len(area_embedding) == dim:
        for i in range(dim):
            combined[i] += area_embedding[i]

    seed_mean = _mean_vector(seeds, dim)
    if seed_mean is not None:
        for i in range(dim):
            combined[i] += 2.0 * seed_mean[i]

    inc_mean = _mean_vector(included_embeddings, dim)
    if inc_mean is not None:
        for i in range(dim):
            combined[i] += inc_mean[i]

    exc_mean = _mean_vector(excluded_embeddings, dim)
    if exc_mean is not None:
        for i in range(dim):
            combined[i] -= 0.5 * exc_mean[i]

    return _l2_normalize(combined)


def _extract_work_row(candidate: dict[str, Any]) -> dict[str, Any]:
    work = candidate.get("works")
    return work if isinstance(work, dict) else {}


def _is_placeholder_title(title: str | None) -> bool:
    cleaned = (title or "").strip()
    return not cleaned or cleaned.startswith("Seed paper (")


def _work_row_to_normalized(work_row: dict[str, Any]) -> NormalizedWork:
    raw_authors = work_row.get("authors") or []
    authors = [
        Author(**a) if isinstance(a, dict) else a
        for a in raw_authors
        if isinstance(a, (dict, Author))
    ]
    published_raw = work_row.get("published_at")
    published_at: date | None = None
    if isinstance(published_raw, date):
        published_at = published_raw
    elif isinstance(published_raw, str) and published_raw.strip():
        try:
            published_at = date.fromisoformat(published_raw[:10])
        except ValueError:
            published_at = None
    return NormalizedWork(
        title=str(work_row.get("title") or "").strip(),
        abstract=work_row.get("abstract") or None,
        authors=authors,
        venue=work_row.get("venue") or None,
        published_at=published_at,
        doi=normalize_doi(work_row.get("doi")),
        arxiv_id=normalize_arxiv_id(work_row.get("arxiv_id")),
        pmid=normalize_pmid(work_row.get("pmid")),
        openalex_id=normalize_openalex_id(work_row.get("openalex_id")),
        s2_paper_id=normalize_s2_id(work_row.get("s2_paper_id")),
        oa_url=work_row.get("oa_url") or None,
        title_fingerprint=str(work_row.get("title_fingerprint") or ""),
        metadata=dict(work_row.get("metadata") or {}),
        discovery_channel="seed",
    )


async def _hydrate_seed_works(
    *,
    existing_candidates: list[dict[str, Any]],
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    stats: dict[str, Any],
    openalex_client: OpenAlexClient | None = None,
    arxiv_client: ArxivClient | None = None,
) -> int:
    """Hydrate seed works missing metadata, OpenAlex ID (when DOI is set), or embedding.

    Updates matching candidate['works'] rows in place so subsequent index building,
    preference embedding computation, and citation/S2 expansion use hydrated data.
    """
    oa: OpenAlexClient | None = openalex_client
    arxiv: ArxivClient | None = arxiv_client
    hydrated_count = 0

    for cand in existing_candidates:
        if not (cand.get("priority") == 1 or cand.get("is_seed")):
            continue
        work_row = _extract_work_row(cand)
        work_id = str(work_row.get("id") or cand.get("work_id") or "")
        if not work_id:
            continue

        doi = normalize_doi(work_row.get("doi"))
        arxiv_id = normalize_arxiv_id(work_row.get("arxiv_id"))
        has_abstract = bool(str(work_row.get("abstract") or "").strip())
        has_embedding = parse_vector(work_row.get("embedding")) is not None
        needs_openalex_id = bool(doi and not work_row.get("openalex_id"))
        needs_fetch = (not has_abstract) or needs_openalex_id
        if not needs_fetch and has_embedding:
            continue

        try:
            hydrated_work: NormalizedWork | None = None
            if needs_fetch:
                if doi:
                    if oa is None:
                        oa = OpenAlexClient(settings)
                    hydrated_work = await oa.get_work_by_doi(doi)
                if hydrated_work is None and arxiv_id:
                    if arxiv is None:
                        arxiv = ArxivClient(settings)
                    hydrated_work = await arxiv.get_arxiv_by_id(arxiv_id)

            work_for_update = hydrated_work or _work_row_to_normalized(work_row)
            title_for_embed = work_for_update.title
            abstract_for_embed = work_for_update.abstract or str(work_row.get("abstract") or "")

            vec: list[float] | None = None
            if not has_embedding and (
                not _is_placeholder_title(title_for_embed) or abstract_for_embed.strip()
            ):
                embed_input = f"{title_for_embed}\n\n{abstract_for_embed}".strip()
                try:
                    vec = gemini.embed_text(embed_input)
                except Exception as exc:
                    logger.warning("Seed paper embedding failed for work %s: %s", work_id, exc)
                    stats["errors"][f"seed_embedding:{work_id}"] = str(exc)

            if hydrated_work is not None or vec is not None:
                updated_row = repo.update_work_metadata(work_id, work_for_update, embedding=vec)
                if isinstance(updated_row, dict) and updated_row:
                    cand["works"] = updated_row
                    hydrated_count += 1
        except Exception as exc:
            logger.warning("Seed paper hydration failed for work %s: %s", work_id, exc)
            stats["errors"][f"seed_hydration:{work_id}"] = str(exc)

    return hydrated_count


def _build_existing_index(candidates: list[dict[str, Any]]) -> dict[str, set[str]]:
    index: dict[str, set[str]] = {
        "work_id": set(),
        "doi": set(),
        "arxiv_id": set(),
        "pmid": set(),
        "openalex_id": set(),
        "s2_paper_id": set(),
        "title_fingerprint": set(),
    }
    for cand in candidates:
        if cand.get("work_id"):
            index["work_id"].add(str(cand["work_id"]))
        work = _extract_work_row(cand)
        if work.get("id"):
            index["work_id"].add(str(work["id"]))
        if (val := normalize_doi(work.get("doi"))):
            index["doi"].add(val)
        if (val := normalize_arxiv_id(work.get("arxiv_id"))):
            index["arxiv_id"].add(val)
        if (val := normalize_pmid(work.get("pmid"))):
            index["pmid"].add(val)
        if (val := normalize_openalex_id(work.get("openalex_id"))):
            index["openalex_id"].add(val)
        if (val := normalize_s2_id(work.get("s2_paper_id"))):
            index["s2_paper_id"].add(val)
        fp = work.get("title_fingerprint") or compute_title_fingerprint(work.get("title"))
        if fp:
            index["title_fingerprint"].add(str(fp))
    return index


def _is_already_seen(work: NormalizedWork, existing: dict[str, set[str]]) -> bool:
    if work.doi and work.doi in existing["doi"]:
        return True
    if work.arxiv_id and work.arxiv_id in existing["arxiv_id"]:
        return True
    if work.pmid and work.pmid in existing["pmid"]:
        return True
    if work.openalex_id and work.openalex_id in existing["openalex_id"]:
        return True
    if work.s2_paper_id and work.s2_paper_id in existing["s2_paper_id"]:
        return True
    return bool(work.title_fingerprint and work.title_fingerprint in existing["title_fingerprint"])


def _matches_exclude_terms(work: NormalizedWork, exclude_terms: list[str]) -> bool:
    if not exclude_terms:
        return False
    blob = f"{work.title} {work.abstract or ''}".lower()
    return any(term.strip().lower() in blob for term in exclude_terms if term.strip())


def _score_candidate(
    work: NormalizedWork,
    channels: list[str],
    work_embedding: list[float] | None,
    preference_embedding: list[float] | None,
    today: date,
    is_historical: bool = False,
) -> float:
    sim = (
        max(0.0, _cosine_similarity(work_embedding, preference_embedding))
        if work_embedding and preference_embedding
        else 0.5
    )
    channel_bonus = min(0.24, max(0, len(channels) - 1) * 0.08)
    graph_bonus = 0.0
    if any(ch in {"openalex_citations", "s2_citations", "s2_recommendations"} for ch in channels):
        graph_bonus = 0.08

    recency_bonus = 0.0
    if not is_historical and work.published_at:
        age_days = max(0, (today - work.published_at).days)
        recency_bonus = max(0.0, 0.1 * (1.0 - min(age_days, 30) / 30.0))

    return sim + channel_bonus + graph_bonus + recency_bonus


def _top_similar_included_titles(
    work_embedding: list[float] | None,
    included_items: list[tuple[str, list[float] | None]],
    k: int = 3,
) -> list[str]:
    if not included_items:
        return []
    if not work_embedding:
        return [title for title, _ in included_items[:k]]
    scored = [
        (_cosine_similarity(work_embedding, inc_vec), title)
        for title, inc_vec in included_items
        if inc_vec is not None
    ]
    scored.sort(key=lambda pair: pair[0], reverse=True)
    return [title for _, title in scored[:k]]


async def _collect_candidates(
    *,
    query_plan: dict[str, Any],
    included_works: list[dict[str, Any]],
    excluded_works: list[dict[str, Any]],
    from_date: date,
    today: date,
    settings: Settings,
    existing_index: dict[str, set[str]] | None = None,
    is_historical: bool = False,
    lookback_days: int = 7,
    target_new: int = 25,
    stats: dict[str, Any] | None = None,
    openalex_client: OpenAlexClient | None = None,
    arxiv_client: ArxivClient | None = None,
    biorxiv_client: BioRxivClient | None = None,
    epmc_client: EuropePMCClient | None = None,
    s2_client: SemanticScholarClient | None = None,
) -> tuple[list[NormalizedWork], dict[str, int], dict[str, str]]:
    """Run Channels A, B, and C with graceful per-channel failure isolation."""
    oa = openalex_client or OpenAlexClient(settings)
    arxiv = arxiv_client or ArxivClient(settings)
    biorxiv = biorxiv_client or BioRxivClient(settings)
    epmc = epmc_client or EuropePMCClient(settings)
    s2 = s2_client or SemanticScholarClient(settings)

    queries = [str(q) for q in (query_plan.get("search_queries") or []) if str(q).strip()]
    keywords = [str(k) for k in (query_plan.get("keywords") or []) if str(k).strip()]
    arxiv_cats = [str(c) for c in (query_plan.get("arxiv_categories") or []) if str(c).strip()]
    biorxiv_cats = [str(c) for c in (query_plan.get("biorxiv_categories") or []) if str(c).strip()]

    is_seen = (
        (lambda w: _is_already_seen(w, existing_index)) if existing_index is not None else None
    )
    daily_max_pages = 2 if target_new > 25 else 1
    hist_target_new = max(40, target_new)

    raw_works: list[NormalizedWork] = []
    channel_counts: dict[str, int] = {}
    channel_errors: dict[str, str] = {}

    # Channel A: OpenAlex search
    oa_found: list[NormalizedWork] = []
    oa_queries = queries[:4] if is_historical else queries[:3]
    for query in oa_queries:
        try:
            if is_historical:
                oa_found.extend(
                    await oa.search_works(
                        query,
                        from_date=from_date,
                        per_page=100,
                        sort="relevance_score:desc",
                        max_pages=8,
                        is_seen=is_seen,
                        target_new=hist_target_new,
                    )
                )
            else:
                oa_found.extend(
                    await oa.search_works(
                        query,
                        from_date=from_date,
                        per_page=20,
                        sort="publication_date:desc",
                        max_pages=daily_max_pages,
                        is_seen=is_seen,
                        target_new=target_new,
                    )
                )
        except Exception as exc:
            logger.warning("OpenAlex search failed for %r: %s", query, exc)
            channel_errors["openalex_search"] = str(exc)
    channel_counts["openalex_search"] = len(oa_found)
    raw_works.extend(oa_found)

    # Channel A: arXiv
    if queries or arxiv_cats:
        try:
            if is_historical:
                found = await arxiv.search(
                    queries=queries[:3],
                    categories=arxiv_cats,
                    from_date=from_date,
                    max_results=50,
                    sort_by="relevance",
                    max_pages=4,
                    is_seen=is_seen,
                    target_new=hist_target_new,
                )
            else:
                found = await arxiv.search(
                    queries=queries[:3],
                    categories=arxiv_cats,
                    from_date=from_date,
                    max_results=25,
                    sort_by="submittedDate",
                    max_pages=daily_max_pages,
                    is_seen=is_seen,
                    target_new=target_new,
                )
            channel_counts["arxiv_search"] = len(found)
            raw_works.extend(found)
        except Exception as exc:
            logger.warning("arXiv search failed: %s", exc)
            channel_errors["arxiv_search"] = str(exc)

    # Channel A: bioRxiv (when bioRxiv categories are configured)
    if biorxiv_cats:
        if is_historical and lookback_days > 90:
            channel_counts["biorxiv_search"] = 0
            if stats is not None:
                stats["biorxiv_skipped_historical"] = True
        else:
            try:
                found = await biorxiv.search(
                    server="biorxiv",
                    from_date=from_date,
                    to_date=today,
                    categories=biorxiv_cats,
                    keywords=keywords[:8],
                    max_pages=3 if is_historical else 2,
                )
                channel_counts["biorxiv_search"] = len(found)
                raw_works.extend(found)
            except Exception as exc:
                logger.warning("bioRxiv search failed: %s", exc)
                channel_errors["biorxiv_search"] = str(exc)

    # Channel A: Europe PMC
    epmc_found: list[NormalizedWork] = []
    epmc_queries = queries[:3] if is_historical else queries[:2]
    for query in epmc_queries:
        try:
            if is_historical:
                epmc_found.extend(
                    await epmc.search(
                        query,
                        from_date=from_date,
                        page_size=100,
                        sort_by="relevance",
                        max_pages=5,
                        is_seen=is_seen,
                        target_new=hist_target_new,
                    )
                )
            else:
                epmc_found.extend(
                    await epmc.search(
                        query,
                        from_date=from_date,
                        page_size=20,
                        sort_by="date",
                        max_pages=daily_max_pages,
                        is_seen=is_seen,
                        target_new=target_new,
                    )
                )
        except Exception as exc:
            logger.warning("Europe PMC search failed for %r: %s", query, exc)
            channel_errors["europe_pmc_search"] = str(exc)
    channel_counts["europe_pmc_search"] = len(epmc_found)
    raw_works.extend(epmc_found)

    # Channel B: Citation expansion via OpenAlex
    inc_oa_ids = [
        str(w["openalex_id"])
        for w in included_works[:15]
        if w.get("openalex_id")
    ]
    if inc_oa_ids:
        try:
            if is_historical:
                found = await oa.get_citing_works(
                    inc_oa_ids,
                    from_date=from_date,
                    per_page=100,
                    sort="cited_by_count:desc",
                    max_pages=5,
                    is_seen=is_seen,
                    target_new=hist_target_new,
                )
            else:
                found = await oa.get_citing_works(
                    inc_oa_ids,
                    from_date=from_date,
                    per_page=25,
                    sort="publication_date:desc",
                    max_pages=daily_max_pages,
                    is_seen=is_seen,
                    target_new=target_new,
                )
            channel_counts["openalex_citations"] = len(found)
            raw_works.extend(found)
        except Exception as exc:
            logger.warning("OpenAlex citations failed: %s", exc)
            channel_errors["openalex_citations"] = str(exc)

    # Channel B: Citation expansion via Semantic Scholar
    inc_s2_ids = [sid for w in included_works if (sid := to_s2_identifier(w))]
    exc_s2_ids = [sid for w in excluded_works if (sid := to_s2_identifier(w))]

    s2_cite_found: list[NormalizedWork] = []
    s2_cite_limit = 50 if is_historical else 15
    for sid in inc_s2_ids[:5]:
        try:
            s2_cite_found.extend(
                await s2.get_citations(sid, limit=s2_cite_limit, from_date=from_date)
            )
        except Exception as exc:
            logger.warning("Semantic Scholar citations failed for %r: %s", sid, exc)
            channel_errors["s2_citations"] = str(exc)
    if inc_s2_ids:
        channel_counts["s2_citations"] = len(s2_cite_found)
        raw_works.extend(s2_cite_found)

    # Channel C: Semantic Scholar Recommendations
    if inc_s2_ids:
        try:
            found = await s2.get_recommendations(
                positive_paper_ids=inc_s2_ids[:20],
                negative_paper_ids=exc_s2_ids[:20] or None,
                limit=100 if is_historical else 25,
            )
            channel_counts["s2_recommendations"] = len(found)
            raw_works.extend(found)
        except Exception as exc:
            logger.warning("Semantic Scholar recommendations failed: %s", exc)
            channel_errors["s2_recommendations"] = str(exc)

    return raw_works, channel_counts, channel_errors


def _run_coro(coro: Any) -> Any:
    try:
        asyncio.get_running_loop()
    except RuntimeError:
        return asyncio.run(coro)
    # Fallback when called inside an already-running event loop (rare sync caller)
    with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
        return pool.submit(asyncio.run, coro).result()


def _clean_str_list(values: Any) -> list[str]:
    if not isinstance(values, list | tuple):
        return []
    cleaned: list[str] = []
    seen: set[str] = set()
    for raw in values:
        item = str(raw).strip()
        if not item:
            continue
        key = item.lower()
        if key in seen:
            continue
        seen.add(key)
        cleaned.append(item)
    return cleaned


def _compute_feedback_fingerprint(
    seed_works: list[dict[str, Any]],
    p2_included_works: list[dict[str, Any]],
    excluded_works: list[dict[str, Any]],
) -> str:
    seed_ids = sorted(
        str(
            w.get("id")
            or w.get("work_id")
            or w.get("doi")
            or w.get("arxiv_id")
            or w.get("title")
            or ""
        )
        for w in seed_works
    )
    payload = (
        f"s:{','.join(seed_ids)}|i:{len(p2_included_works) // 3}|x:{len(excluded_works) // 3}"
    )
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()[:16]


def _build_pending_suggestion(
    *,
    source: str,
    model_used: str,
    rationale: str,
    description: str,
    keywords: list[str],
    search_queries: list[str],
    exclude_terms: list[str],
    arxiv_categories: list[str],
    biorxiv_categories: list[str],
    seed_count: int,
    included_count: int,
    excluded_count: int,
    fingerprint: str,
) -> dict[str, Any]:
    return {
        "generated_at": datetime.now(UTC).isoformat(),
        "source": source,
        "model_used": model_used,
        "rationale": str(rationale or "").strip(),
        "description": str(description or "").strip(),
        "keywords": _clean_str_list(keywords),
        "search_queries": _clean_str_list(search_queries),
        "exclude_terms": _clean_str_list(exclude_terms),
        "arxiv_categories": _clean_str_list(arxiv_categories),
        "biorxiv_categories": _clean_str_list(biorxiv_categories),
        "seed_count": seed_count,
        "included_count": included_count,
        "excluded_count": excluded_count,
        "fingerprint": fingerprint,
    }


def _enrich_feedback_work(work_row: dict[str, Any], cand: dict[str, Any]) -> dict[str, Any]:
    enriched = dict(work_row)
    if cand.get("tldr") and not enriched.get("tldr"):
        enriched["tldr"] = cand.get("tldr")
    if cand.get("exclude_reason") and not enriched.get("exclude_reason"):
        enriched["exclude_reason"] = cand.get("exclude_reason")
    return enriched


def _load_user_llm_settings(repo: Any, area: dict[str, Any]) -> dict[str, dict[str, str]]:
    user_id = area.get("user_id")
    getter = getattr(repo, "get_user_llm_settings", None)
    if not user_id or not callable(getter):
        return {"models": {}, "prompts": {}}
    raw = getter(str(user_id))
    if not isinstance(raw, dict):
        return {"models": {}, "prompts": {}}
    models = raw.get("models") if isinstance(raw.get("models"), dict) else {}
    prompts = raw.get("prompts") if isinstance(raw.get("prompts"), dict) else {}
    return {"models": models, "prompts": prompts}


def run_area_discovery(
    area: dict[str, Any],
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    lookback_days: int | None = None,
    max_candidates: int | None = None,
    auto_decline_threshold: float | None = None,
    *,
    openalex_client: OpenAlexClient | None = None,
    arxiv_client: ArxivClient | None = None,
    biorxiv_client: BioRxivClient | None = None,
    epmc_client: EuropePMCClient | None = None,
    s2_client: SemanticScholarClient | None = None,
) -> dict[str, Any]:
    """Run independent hybrid discovery, dedup, ranking, and triage for one area."""
    area_id = str(area["id"])
    area_name = str(area.get("name") or "")
    area_description = str(area.get("description") or "")
    existing_config = dict(area.get("query_config") or {})

    run = repo.create_scan_run(area_id)
    run_id = str(run.get("id") or "")
    stats: dict[str, Any] = {"channels": {}, "errors": {}}

    try:
        today = date.today()
        effective_lookback = max(
            1,
            lookback_days if lookback_days is not None else settings.lookback_days_default,
        )
        is_historical = effective_lookback > 30
        if max_candidates is not None:
            effective_max_candidates = max(1, min(100, int(max_candidates)))
        elif effective_lookback >= 365:
            effective_max_candidates = max(
                1, min(100, int(settings.historical_triage_limit_per_area))
            )
        else:
            effective_max_candidates = max(0, int(settings.daily_triage_limit_per_area))
        effective_threshold = (
            _normalize_auto_decline_threshold(auto_decline_threshold)
            if auto_decline_threshold is not None
            else _normalize_auto_decline_threshold(existing_config.get("auto_decline_threshold"))
        )
        from_date = today - timedelta(days=effective_lookback)

        stats["lookback_days"] = effective_lookback
        stats["historical_mode"] = is_historical
        stats["max_candidates"] = effective_max_candidates
        stats["auto_decline_threshold"] = effective_threshold

        # 1. Load existing candidates strictly for this area
        existing_candidates = repo.list_area_candidates(area_id)

        # 1b. Hydrate seed works missing metadata, OpenAlex ID, or embeddings
        stats["seeds_hydrated"] = _run_coro(
            _hydrate_seed_works(
                existing_candidates=existing_candidates,
                repo=repo,
                gemini=gemini,
                settings=settings,
                stats=stats,
                openalex_client=openalex_client,
                arxiv_client=arxiv_client,
            )
        )

        existing_index = _build_existing_index(existing_candidates)

        seed_works: list[dict[str, Any]] = []
        p2_included_works: list[dict[str, Any]] = []
        excluded_works: list[dict[str, Any]] = []
        seed_feedback_works: list[dict[str, Any]] = []
        p2_feedback_works: list[dict[str, Any]] = []
        excluded_feedback_works: list[dict[str, Any]] = []
        seed_embeddings: list[list[float]] = []
        included_embeddings: list[list[float]] = []
        excluded_embeddings: list[list[float]] = []
        included_titles_with_vecs: list[tuple[str, list[float] | None]] = []

        for cand in existing_candidates:
            work_row = _extract_work_row(cand)
            vec = parse_vector(work_row.get("embedding"))
            decision = cand.get("decision")
            is_p1_seed = cand.get("priority") == 1 or bool(cand.get("is_seed"))
            if is_p1_seed:
                seed_works.append(work_row)
                seed_feedback_works.append(_enrich_feedback_work(work_row, cand))
                if vec is not None:
                    seed_embeddings.append(vec)
                if work_row.get("title"):
                    included_titles_with_vecs.append((str(work_row["title"]), vec))
            elif decision == "included":
                p2_included_works.append(work_row)
                p2_feedback_works.append(_enrich_feedback_work(work_row, cand))
                if vec is not None:
                    included_embeddings.append(vec)
                if work_row.get("title"):
                    included_titles_with_vecs.append((str(work_row["title"]), vec))
            elif (
                decision == "excluded"
                and cand.get("exclude_reason") != AUTO_DECLINE_EXCLUDE_REASON
            ):
                # Keep auto-declined papers out of negative preference vectors & S2 feedback;
                # they remain in existing_index so they are never re-discovered.
                excluded_works.append(work_row)
                excluded_feedback_works.append(_enrich_feedback_work(work_row, cand))
                if vec is not None:
                    excluded_embeddings.append(vec)

        # Anchor citation expansion and S2 recommendations with P1 seeds first.
        included_works = seed_works + p2_included_works
        stats["seed_count"] = len(seed_works)
        stats["priority2_count"] = len(p2_included_works)

        # 2. Compute per-area preference embedding (P1 seeds weighted 2.0 vs P2 1.0)
        area_embedding = gemini.embed_text(f"{area_name}\n\n{area_description}")
        preference_embedding = compute_preference_embedding(
            area_embedding=area_embedding,
            included_embeddings=included_embeddings,
            excluded_embeddings=excluded_embeddings,
            seed_embeddings=seed_embeddings,
        )

        llm_settings = _load_user_llm_settings(repo, area)
        llm_models = llm_settings["models"]
        llm_prompts = llm_settings["prompts"]
        triage_model = llm_models.get("triage")

        # 3. Non-destructive query/scope suggestions: never mutate active query_config keys
        # or area.description automatically. Proposals live strictly in
        # stored_config["pending_suggestions"].
        stored_config = dict(existing_config)
        query_plan = dict(existing_config)
        effective_model = triage_model or settings.gemini_triage_model
        llm_call_kwargs: dict[str, Any] = {}
        if triage_model:
            llm_call_kwargs["model"] = triage_model
        if llm_prompts:
            llm_call_kwargs["prompts"] = llm_prompts

        existing_pending = (
            existing_config.get("pending_suggestions")
            if isinstance(existing_config.get("pending_suggestions"), dict)
            else None
        )
        has_meaningful_feedback = (
            len(seed_works) > 0 or len(p2_included_works) >= 3 or len(excluded_works) >= 3
        )
        fingerprint = _compute_feedback_fingerprint(
            seed_works, p2_included_works, excluded_works
        )
        last_fingerprint = existing_config.get("last_suggestion_fingerprint")
        existing_pending_fp = existing_pending.get("fingerprint") if existing_pending else None
        existing_pending_source = existing_pending.get("source") if existing_pending else None

        if not existing_config.get("search_queries") and not existing_pending:
            suggested_queries: list[str] = []
            try:
                if has_meaningful_feedback:
                    refinement = gemini.suggest_area_refinement(
                        area_name,
                        area_description,
                        existing_config,
                        seed_feedback_works,
                        p2_feedback_works,
                        excluded_feedback_works,
                        **llm_call_kwargs,
                    )
                    suggested_queries = list(refinement.search_queries)
                    stored_config["pending_suggestions"] = _build_pending_suggestion(
                        source="initial_scan",
                        model_used=effective_model,
                        rationale=refinement.rationale,
                        description=refinement.description,
                        keywords=refinement.keywords,
                        search_queries=refinement.search_queries,
                        exclude_terms=refinement.exclude_terms,
                        arxiv_categories=refinement.arxiv_categories,
                        biorxiv_categories=refinement.biorxiv_categories,
                        seed_count=len(seed_works),
                        included_count=len(p2_included_works),
                        excluded_count=len(excluded_works),
                        fingerprint=fingerprint,
                    )
                else:
                    expanded = gemini.expand_area_query(
                        area_name,
                        area_description,
                        existing_config,
                        **llm_call_kwargs,
                    )
                    suggested_queries = list(expanded.search_queries)
                    stored_config["pending_suggestions"] = _build_pending_suggestion(
                        source="initial_scan",
                        model_used=effective_model,
                        rationale=(
                            "Initial query plan generated from your area description; "
                            "review and accept to activate."
                        ),
                        description=area_description,
                        keywords=expanded.keywords,
                        search_queries=expanded.search_queries,
                        exclude_terms=expanded.exclude_terms,
                        arxiv_categories=expanded.arxiv_categories,
                        biorxiv_categories=expanded.biorxiv_categories,
                        seed_count=len(seed_works),
                        included_count=len(p2_included_works),
                        excluded_count=len(excluded_works),
                        fingerprint=fingerprint,
                    )
                stats["refinement_suggestion_generated"] = True
                stats["refinement_suggestion_source"] = "initial_scan"
            except Exception as exc:
                logger.warning("Initial area query suggestion failed for %s: %s", area_id, exc)
                stats["errors"]["area_refinement"] = str(exc)

            # In-memory query_plan only: preserve all user-provided keywords/excludes/categories
            # and populate search_queries solely so scan #1 can retrieve papers.
            query_plan["search_queries"] = (
                _clean_str_list(suggested_queries)
                or _clean_str_list(existing_config.get("keywords"))
                or ([area_name] if area_name.strip() else [])
            )
        elif (
            has_meaningful_feedback
            and fingerprint != last_fingerprint
            and existing_pending_fp != fingerprint
            and existing_pending_source != "on_demand"
        ):
            try:
                refinement = gemini.suggest_area_refinement(
                    area_name,
                    area_description,
                    existing_config,
                    seed_feedback_works,
                    p2_feedback_works,
                    excluded_feedback_works,
                    **llm_call_kwargs,
                )
                stored_config["pending_suggestions"] = _build_pending_suggestion(
                    source="feedback_loop",
                    model_used=effective_model,
                    rationale=refinement.rationale,
                    description=refinement.description,
                    keywords=refinement.keywords,
                    search_queries=refinement.search_queries,
                    exclude_terms=refinement.exclude_terms,
                    arxiv_categories=refinement.arxiv_categories,
                    biorxiv_categories=refinement.biorxiv_categories,
                    seed_count=len(seed_works),
                    included_count=len(p2_included_works),
                    excluded_count=len(excluded_works),
                    fingerprint=fingerprint,
                )
                stats["refinement_suggestion_generated"] = True
                stats["refinement_suggestion_source"] = "feedback_loop"
            except Exception as exc:
                logger.warning("Feedback loop area refinement failed for %s: %s", area_id, exc)
                stats["errors"]["area_refinement"] = str(exc)

        if not query_plan.get("search_queries"):
            pending_queries = _clean_str_list(
                (stored_config.get("pending_suggestions") or {}).get("search_queries")
                if isinstance(stored_config.get("pending_suggestions"), dict)
                else []
            )
            query_plan["search_queries"] = (
                pending_queries
                or _clean_str_list(existing_config.get("keywords"))
                or ([area_name] if area_name.strip() else [])
            )

        repo.update_area_scan_state(
            area_id=area_id,
            preference_embedding=preference_embedding,
            query_config=stored_config,
        )

        # 4. Collect candidates from Channels A, B, C
        raw_works, channel_counts, channel_errors = _run_coro(
            _collect_candidates(
                query_plan=query_plan,
                included_works=included_works,
                excluded_works=excluded_works,
                from_date=from_date,
                today=today,
                settings=settings,
                existing_index=existing_index,
                is_historical=is_historical,
                lookback_days=effective_lookback,
                target_new=effective_max_candidates,
                stats=stats,
                openalex_client=openalex_client,
                arxiv_client=arxiv_client,
                biorxiv_client=biorxiv_client,
                epmc_client=epmc_client,
                s2_client=s2_client,
            )
        )
        stats["channels"] = channel_counts
        stats["errors"].update(channel_errors)
        stats["raw_collected"] = len(raw_works)

        # 5. Deduplicate across channels and skip works already in this area
        deduped = deduplicate_works(raw_works)
        stats["deduped_count"] = len(deduped)

        exclude_terms = [str(t) for t in (query_plan.get("exclude_terms") or []) if str(t).strip()]
        fresh_candidates: list[tuple[NormalizedWork, list[str]]] = []
        skipped_existing = 0
        skipped_excluded_terms = 0
        for work, channels in deduped:
            if _is_already_seen(work, existing_index):
                skipped_existing += 1
                continue
            if _matches_exclude_terms(work, exclude_terms):
                skipped_excluded_terms += 1
                continue
            fresh_candidates.append((work, channels))

        stats["skipped_existing"] = skipped_existing
        stats["skipped_exclude_terms"] = skipped_excluded_terms
        candidates_found = len(fresh_candidates)

        # 6. Embed fresh candidates & rank
        embeddings: list[list[float] | None] = [None] * len(fresh_candidates)
        if fresh_candidates:
            try:
                texts = [f"{w.title}\n\n{w.abstract or ''}" for w, _ in fresh_candidates]
                batch_vecs = gemini.embed_texts(texts)
                for idx, vec in enumerate(batch_vecs[: len(fresh_candidates)]):
                    embeddings[idx] = vec
            except Exception as exc:
                logger.warning("Candidate embedding failed for area %s: %s", area_id, exc)
                stats["errors"]["candidate_embeddings"] = str(exc)

        ranked: list[tuple[float, NormalizedWork, list[str], list[float] | None]] = []
        for idx, (work, channels) in enumerate(fresh_candidates):
            vec = embeddings[idx]
            rank_score = _score_candidate(
                work,
                channels,
                vec,
                preference_embedding,
                today,
                is_historical=is_historical,
            )
            ranked.append((rank_score, work, channels, vec))
        ranked.sort(key=lambda item: item[0], reverse=True)

        selected = ranked[: max(0, effective_max_candidates)]

        # 7. Generate TL;DR cards (bounded parallelism) and persist works + area_candidates
        def _score_one(
            item: tuple[float, NormalizedWork, list[str], list[float] | None],
        ) -> tuple[float, NormalizedWork, list[str], list[float] | None, float, str, str]:
            rank_score, work, channels, vec = item
            similar_titles = _top_similar_included_titles(vec, included_titles_with_vecs, k=3)
            try:
                triage_kwargs: dict[str, Any] = {}
                if triage_model:
                    triage_kwargs["model"] = triage_model
                if llm_prompts:
                    triage_kwargs["prompts"] = llm_prompts
                card = gemini.generate_triage_card(
                    area_name=area_name,
                    area_description=area_description,
                    work=work,
                    channels=channels,
                    similar_included_titles=similar_titles,
                    **triage_kwargs,
                )
                relevance_score = card.relevance_score
                tldr = card.tldr
                match_rationale = card.match_rationale
            except Exception as exc:
                logger.warning("Triage card generation failed for %r: %s", work.title, exc)
                relevance_score = max(0.0, min(1.0, rank_score))
                tldr = (work.abstract[:240].strip() + "...") if work.abstract else work.title
                match_rationale = f"Matched via {', '.join(channels) or 'discovery pipeline'}."
            return rank_score, work, channels, vec, relevance_score, tldr, match_rationale

        if len(selected) > 1:
            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                scored_cards = list(pool.map(_score_one, selected))
        else:
            scored_cards = [_score_one(item) for item in selected]

        candidates_added = 0
        auto_declined_count = 0
        for _rank_score, work, channels, vec, relevance_score, tldr, match_rationale in scored_cards:
            work_row, _created = repo.find_or_upsert_work(work, embedding=vec)
            work_id = str(work_row["id"])
            if work_id in existing_index["work_id"]:
                continue

            is_auto_declined = (
                effective_threshold is not None and relevance_score < effective_threshold
            )
            if is_auto_declined:
                repo.upsert_area_candidate(
                    area_id=area_id,
                    work_id=work_id,
                    scan_run_id=run_id or None,
                    channels=channels,
                    relevance_score=relevance_score,
                    match_rationale=match_rationale,
                    tldr=tldr,
                    is_seed=False,
                    decision="excluded",
                    exclude_reason=AUTO_DECLINE_EXCLUDE_REASON,
                    decided_at=datetime.now(UTC).isoformat(),
                )
                auto_declined_count += 1
            else:
                repo.upsert_area_candidate(
                    area_id=area_id,
                    work_id=work_id,
                    scan_run_id=run_id or None,
                    channels=channels,
                    relevance_score=relevance_score,
                    match_rationale=match_rationale,
                    tldr=tldr,
                    is_seed=False,
                    decision="pending",
                )
                candidates_added += 1
            existing_index["work_id"].add(work_id)

        stats["selected_for_triage"] = len(selected)
        stats["evaluated_count"] = candidates_added + auto_declined_count
        stats["auto_declined"] = auto_declined_count
        repo.finish_scan_run(
            run_id=run_id,
            status="completed",
            candidates_found=candidates_found,
            candidates_added=candidates_added,
            stats=stats,
        )
        return {
            "area_id": area_id,
            "area_name": area_name,
            "scan_run_id": run_id,
            "status": "completed",
            "candidates_found": candidates_found,
            "candidates_added": candidates_added,
            "auto_declined": auto_declined_count,
            "stats": stats,
        }
    except Exception as exc:
        logger.exception("Discovery failed for area %s", area_id)
        repo.finish_scan_run(
            run_id=run_id,
            status="failed",
            candidates_found=0,
            candidates_added=0,
            stats=stats,
            error_message=str(exc),
        )
        raise


def generate_area_refinement_suggestion(
    area: dict[str, Any],
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    *,
    model_override: str | None = None,
    user_guidance: str | None = None,
) -> dict[str, Any]:
    """Generate an on-demand non-destructive refinement suggestion for one area."""
    area_id = str(area["id"])
    area_name = str(area.get("name") or "")
    area_description = str(area.get("description") or "")
    existing_config = dict(area.get("query_config") or {})

    existing_candidates = repo.list_area_candidates(area_id)
    seed_works: list[dict[str, Any]] = []
    p2_included_works: list[dict[str, Any]] = []
    excluded_works: list[dict[str, Any]] = []
    seed_feedback_works: list[dict[str, Any]] = []
    p2_feedback_works: list[dict[str, Any]] = []
    excluded_feedback_works: list[dict[str, Any]] = []

    for cand in existing_candidates:
        work_row = _extract_work_row(cand)
        decision = cand.get("decision")
        is_p1_seed = cand.get("priority") == 1 or bool(cand.get("is_seed"))
        if is_p1_seed:
            seed_works.append(work_row)
            seed_feedback_works.append(_enrich_feedback_work(work_row, cand))
        elif decision == "included":
            p2_included_works.append(work_row)
            p2_feedback_works.append(_enrich_feedback_work(work_row, cand))
        elif (
            decision == "excluded"
            and cand.get("exclude_reason") != AUTO_DECLINE_EXCLUDE_REASON
        ):
            excluded_works.append(work_row)
            excluded_feedback_works.append(_enrich_feedback_work(work_row, cand))

    llm_settings = _load_user_llm_settings(repo, area)
    llm_models = llm_settings["models"]
    llm_prompts = llm_settings["prompts"]
    effective_model = (
        model_override
        or llm_models.get("synthesis")
        or llm_models.get("triage")
        or settings.gemini_triage_model
    )
    fingerprint = _compute_feedback_fingerprint(seed_works, p2_included_works, excluded_works)

    llm_kwargs: dict[str, Any] = {"model": effective_model}
    if llm_prompts:
        llm_kwargs["prompts"] = llm_prompts
    if user_guidance and user_guidance.strip():
        llm_kwargs["user_guidance"] = user_guidance.strip()

    refinement = gemini.suggest_area_refinement(
        area_name,
        area_description,
        existing_config,
        seed_feedback_works,
        p2_feedback_works,
        excluded_feedback_works,
        **llm_kwargs,
    )

    stored_config = dict(existing_config)
    pending_suggestion = _build_pending_suggestion(
        source="on_demand",
        model_used=effective_model,
        rationale=refinement.rationale,
        description=refinement.description,
        keywords=refinement.keywords,
        search_queries=refinement.search_queries,
        exclude_terms=refinement.exclude_terms,
        arxiv_categories=refinement.arxiv_categories,
        biorxiv_categories=refinement.biorxiv_categories,
        seed_count=len(seed_works),
        included_count=len(p2_included_works),
        excluded_count=len(excluded_works),
        fingerprint=fingerprint,
    )
    stored_config["pending_suggestions"] = pending_suggestion
    repo.update_area_query_config(area_id, stored_config)

    return {
        "area_id": area_id,
        "area_name": area_name,
        "status": "completed",
        "source": "on_demand",
        "model_used": effective_model,
        "seed_count": len(seed_works),
        "included_count": len(p2_included_works),
        "excluded_count": len(excluded_works),
        "fingerprint": fingerprint,
        "pending_suggestions": pending_suggestion,
    }


def run_all_areas_discovery(
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    area_id: str | None = None,
    lookback_days: int | None = None,
    max_candidates: int | None = None,
    auto_decline_threshold: float | None = None,
) -> list[dict[str, Any]]:
    """Run independent discovery for each active scientific area."""
    areas = repo.list_active_areas(area_id=area_id)
    results: list[dict[str, Any]] = []
    for area in areas:
        try:
            result = run_area_discovery(
                area=area,
                repo=repo,
                gemini=gemini,
                settings=settings,
                lookback_days=lookback_days,
                max_candidates=max_candidates,
                auto_decline_threshold=auto_decline_threshold,
            )
            results.append(result)
        except Exception as exc:
            results.append(
                {
                    "area_id": str(area.get("id") or ""),
                    "area_name": str(area.get("name") or ""),
                    "status": "failed",
                    "error": str(exc),
                }
            )
    return results
