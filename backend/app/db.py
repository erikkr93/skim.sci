import json
import logging
import math
from collections.abc import Callable
from datetime import UTC, date, datetime
from typing import Any

from supabase import create_client

from app.config import Settings
from app.models import (
    AreaSynthesisAnswerOutput,
    BridgeRecipeOutput,
    ChildQuestionSpec,
    EvidenceLinkOutput,
    NormalizedWork,
    PaperQuestionAnswerOutput,
    PaperRelationOutput,
    QuestionMutation,
    snap_half_step,
)
from app.sources.dedup import canonicalize_work, compute_title_fingerprint, work_identity_keys

logger = logging.getLogger(__name__)

STORAGE_BUCKET = "paper-fulltext"

_ACTIVE_QUESTION_STATUSES = frozenset({"open", "active", "partially_addressed"})
_CONTRADICTION_ROLES = frozenset({"contradicts", "complicates"})
_CONTRADICTION_POLARITIES = frozenset({"contradicting", "complicating"})
_MAX_ACTIVE_QUESTIONS_DEFAULT = 20


def _utc_now_iso() -> str:
    return datetime.now(UTC).isoformat()


def parse_vector(value: Any) -> list[float] | None:
    """Parse a pgvector column returned as list[float] or JSON string."""
    if value is None:
        return None
    if isinstance(value, list | tuple):
        return [float(v) for v in value]
    if isinstance(value, str):
        raw = value.strip()
        if not raw:
            return None
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError:
            raw = raw.strip("[]")
            if not raw:
                return None
            return [float(x) for x in raw.split(",")]
        if isinstance(parsed, list):
            return [float(v) for v in parsed]
    return None


def _serialize_vector(vec: list[float] | None) -> list[float] | None:
    if vec is None:
        return None
    return [float(v) for v in vec]


def _clamp_score(value: float) -> float:
    return max(0.0, min(1.0, float(value)))


def _cosine_similarity(vec_a: list[float] | None, vec_b: list[float] | None) -> float:
    if not vec_a or not vec_b or len(vec_a) != len(vec_b):
        return 0.0
    dot = sum(a * b for a, b in zip(vec_a, vec_b, strict=True))
    norm_a = math.sqrt(sum(a * a for a in vec_a))
    norm_b = math.sqrt(sum(b * b for b in vec_b))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return dot / (norm_a * norm_b)


def _parse_date(value: Any) -> date | None:
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    if not isinstance(value, str):
        return None
    raw = value.strip()
    if not raw:
        return None
    try:
        return date.fromisoformat(raw[:10])
    except ValueError:
        pass
    if len(raw) >= 4 and raw[:4].isdigit():
        try:
            return date(int(raw[:4]), 1, 1)
        except ValueError:
            return None
    return None


def _compute_momentum_score(
    question: dict[str, Any],
    evidence_rows: list[dict[str, Any]],
    work_pub_dates: dict[str, date],
    today: date,
) -> float:
    impact = max(0.0, min(5.0, float(question.get("impact_score") or 0.0)))
    feasibility = max(0.0, min(5.0, float(question.get("feasibility_score") or 0.0)))
    recency_sum = 0.0
    has_signal = (
        question.get("archetype") == "pareto_bridge"
        or question.get("tier_profile") == "t1_t2_bridge"
    )
    for ev in evidence_rows:
        wid = str(ev.get("work_id") or "")
        pub_date = work_pub_dates.get(wid)
        if pub_date is None and isinstance(ev.get("works"), dict):
            pub_date = _parse_date(ev["works"].get("published_at"))
        if pub_date is None:
            pub_date = _parse_date(ev.get("created_at"))
        if pub_date is not None:
            delta_days = max(0, (today - pub_date).days)
            recency_sum += 0.5 ** (delta_days / 180.0)
        else:
            recency_sum += 0.5
        if (
            str(ev.get("evidence_role") or "") in _CONTRADICTION_ROLES
            or str(ev.get("polarity") or "") in _CONTRADICTION_POLARITIES
        ):
            has_signal = True
    indicator = 1.0 if has_signal else 0.0
    return round(
        0.35 * (impact / 5.0)
        + 0.25 * (feasibility / 5.0)
        + 0.25 * math.tanh(recency_sum)
        + 0.15 * indicator,
        6,
    )


def _is_valid_bridge_recipe(recipe: BridgeRecipeOutput | None) -> bool:
    if recipe is None:
        return False
    return bool(
        recipe.t1_chassis.strip()
        and recipe.t2_intrusion.strip()
        and recipe.dropped_leap.strip()
    )


def _filter_evidence_links(
    links: list[EvidenceLinkOutput],
    valid_work_ids: set[str] | None,
) -> list[EvidenceLinkOutput]:
    filtered: list[EvidenceLinkOutput] = []
    for link in links:
        wid = str(link.work_id or "").strip()
        note = str(link.finding_note or "").strip()
        if not wid or not note:
            continue
        if valid_work_ids is not None and wid not in valid_work_ids:
            continue
        filtered.append(link.model_copy(update={"work_id": wid, "finding_note": note}))
    return filtered


def _extract_v2_fields(obj: QuestionMutation | ChildQuestionSpec) -> dict[str, Any]:
    fields: dict[str, Any] = {}
    for key in (
        "short_title",
        "archetype",
        "tier_profile",
        "impact_score",
        "impact_rationale",
        "feasibility_score",
        "feasibility_rationale",
        "unlock_summary",
        "first_wedge",
    ):
        val = getattr(obj, key, None)
        if val is not None:
            if key in ("impact_score", "feasibility_score"):
                snapped = snap_half_step(val)
                if snapped is not None:
                    fields[key] = snapped
            elif key == "short_title":
                if isinstance(val, str):
                    trimmed = val.strip()
                    if trimmed:
                        fields[key] = trimmed
            else:
                fields[key] = val.strip() if isinstance(val, str) else val
    recipe = getattr(obj, "bridge_recipe", None)
    if recipe is not None:
        fields["bridge_recipe"] = recipe.model_dump()
    return fields


def _select_merge_survivor(source_rows: list[dict[str, Any]]) -> dict[str, Any] | None:
    pinned = [row for row in source_rows if bool(row.get("is_pinned"))]
    if len(pinned) >= 2:
        return None
    if len(pinned) == 1:
        return pinned[0]
    ordered = sorted(
        source_rows,
        key=lambda row: (
            str(row.get("created_at") or "9999-12-31T23:59:59+00:00"),
            str(row.get("id") or ""),
        ),
    )
    return ordered[0] if ordered else None


class SkimRepository:
    """Data access layer for Supabase Postgres tables and paper-fulltext Storage."""

    def __init__(self, settings: Settings, client: Any | None = None) -> None:
        self.settings = settings
        self.client = (
            client
            if client is not None
            else create_client(settings.supabase_url, settings.supabase_service_role_key)
        )
        self._llm_settings_cache: dict[str, dict[str, dict[str, str]]] = {}

    def get_user_llm_settings(self, user_id: str) -> dict[str, dict[str, str]]:
        """Fetch and cache per-user LLM model, prompt, and thinking-level overrides."""
        uid = str(user_id or "").strip()
        if not uid:
            return {"models": {}, "prompts": {}, "thinking_levels": {}}
        if uid in self._llm_settings_cache:
            return self._llm_settings_cache[uid]
        result: dict[str, dict[str, str]] = {
            "models": {},
            "prompts": {},
            "thinking_levels": {},
        }
        try:
            try:
                resp = (
                    self.client.table("user_llm_settings")
                    .select("models, prompts, thinking_levels")
                    .eq("user_id", uid)
                    .limit(1)
                    .execute()
                )
            except Exception as col_exc:
                if "thinking_levels" not in str(col_exc).lower():
                    raise
                logger.warning(
                    "user_llm_settings.thinking_levels unavailable; falling back: %s", col_exc
                )
                resp = (
                    self.client.table("user_llm_settings")
                    .select("models, prompts")
                    .eq("user_id", uid)
                    .limit(1)
                    .execute()
                )
            rows = resp.data or []
            if rows and isinstance(rows[0], dict):
                raw_models = rows[0].get("models")
                if isinstance(raw_models, dict):
                    result["models"] = {
                        str(k): v.strip()
                        for k, v in raw_models.items()
                        if isinstance(k, str) and isinstance(v, str) and v.strip()
                    }
                raw_prompts = rows[0].get("prompts")
                if isinstance(raw_prompts, dict):
                    result["prompts"] = {
                        str(k): v.strip()
                        for k, v in raw_prompts.items()
                        if isinstance(k, str) and isinstance(v, str) and v.strip()
                    }
                raw_thinking = rows[0].get("thinking_levels")
                if isinstance(raw_thinking, dict):
                    result["thinking_levels"] = {
                        str(k): v.strip().lower()
                        for k, v in raw_thinking.items()
                        if isinstance(k, str) and isinstance(v, str) and v.strip()
                    }
        except Exception as exc:
            logger.warning("Failed to load user_llm_settings for %s: %s", uid, exc)
            return {"models": {}, "prompts": {}, "thinking_levels": {}}
        self._llm_settings_cache[uid] = result
        return result

    def list_active_areas(self, area_id: str | None = None) -> list[dict[str, Any]]:
        """List scan-enabled scientific areas, optionally filtered to a single area_id."""
        query = self.client.table("scientific_areas").select("*")
        if area_id:
            query = query.eq("id", area_id)
        else:
            query = query.eq("scan_enabled", True)
        resp = query.execute()
        return list(resp.data or [])

    def get_area(self, area_id: str) -> dict[str, Any] | None:
        """Fetch a single scientific area by ID."""
        resp = (
            self.client.table("scientific_areas")
            .select("*")
            .eq("id", area_id)
            .limit(1)
            .execute()
        )
        rows = resp.data or []
        return rows[0] if rows else None

    def update_area_scan_state(
        self,
        area_id: str,
        preference_embedding: list[float] | None,
        query_config: dict[str, Any] | None = None,
    ) -> None:
        """Update an area's preference embedding, query_config, and last_scanned_at."""
        payload: dict[str, Any] = {"last_scanned_at": _utc_now_iso()}
        if preference_embedding is not None:
            payload["preference_embedding"] = _serialize_vector(preference_embedding)
        if query_config is not None:
            payload["query_config"] = query_config
        self.client.table("scientific_areas").update(payload).eq("id", area_id).execute()

    def update_area_query_config(
        self,
        area_id: str,
        query_config: dict[str, Any],
    ) -> None:
        """Update only an area's query_config without bumping last_scanned_at."""
        (
            self.client.table("scientific_areas")
            .update({"query_config": query_config})
            .eq("id", area_id)
            .execute()
        )

    def update_area_last_synthesized(self, area_id: str) -> None:
        """Stamp last_synthesized_at after a successful synthesis run."""
        (
            self.client.table("scientific_areas")
            .update({"last_synthesized_at": _utc_now_iso()})
            .eq("id", area_id)
            .execute()
        )

    def create_scan_run(self, area_id: str) -> dict[str, Any]:
        """Create a new running row in area_scan_runs."""
        resp = (
            self.client.table("area_scan_runs")
            .insert({"area_id": area_id, "status": "running", "started_at": _utc_now_iso()})
            .execute()
        )
        return (resp.data or [{}])[0]

    def finish_scan_run(
        self,
        run_id: str,
        status: str,
        candidates_found: int,
        candidates_added: int,
        stats: dict[str, Any],
        error_message: str | None = None,
    ) -> None:
        """Finalize an area_scan_runs row."""
        payload: dict[str, Any] = {
            "status": status,
            "finished_at": _utc_now_iso(),
            "candidates_found": int(candidates_found),
            "candidates_added": int(candidates_added),
            "stats": stats,
            "error_message": error_message,
        }
        self.client.table("area_scan_runs").update(payload).eq("id", run_id).execute()

    def _find_existing_work(self, work: NormalizedWork) -> dict[str, Any] | None:
        for column, value in work_identity_keys(work):
            resp = (
                self.client.table("works")
                .select("*")
                .eq(column, value)
                .limit(1)
                .execute()
            )
            rows = resp.data or []
            if rows:
                return rows[0]
        return None

    def find_or_upsert_work(
        self,
        work: NormalizedWork,
        embedding: list[float] | None = None,
    ) -> tuple[dict[str, Any], bool]:
        """Find a canonical work by dedup keys, merging new info, or insert a new row.

        Returns (work_row, created).
        """
        canon = canonicalize_work(work)
        existing = self._find_existing_work(canon)
        authors_payload = [a.model_dump(exclude_none=True) for a in canon.authors]

        if existing is not None:
            updates: dict[str, Any] = {}
            for field in (
                "doi",
                "arxiv_id",
                "pmid",
                "openalex_id",
                "s2_paper_id",
                "oa_url",
                "venue",
            ):
                new_val = getattr(canon, field)
                if new_val and not existing.get(field):
                    updates[field] = new_val
            if canon.title_fingerprint and not existing.get("title_fingerprint"):
                updates["title_fingerprint"] = canon.title_fingerprint
            if canon.published_at and not existing.get("published_at"):
                updates["published_at"] = canon.published_at.isoformat()
            if canon.abstract and (
                not existing.get("abstract")
                or len(canon.abstract) > len(str(existing.get("abstract")))
            ):
                updates["abstract"] = canon.abstract
            if authors_payload and not existing.get("authors"):
                updates["authors"] = authors_payload
            if embedding is not None and existing.get("embedding") is None:
                updates["embedding"] = _serialize_vector(embedding)
            if canon.metadata:
                merged_meta = dict(existing.get("metadata") or {})
                for key, val in canon.metadata.items():
                    if val is not None and key not in merged_meta:
                        merged_meta[key] = val
                if merged_meta != (existing.get("metadata") or {}):
                    updates["metadata"] = merged_meta

            if updates:
                resp = (
                    self.client.table("works")
                    .update(updates)
                    .eq("id", existing["id"])
                    .execute()
                )
                row = (resp.data or [None])[0]
                return (row if row is not None else {**existing, **updates}), False
            return existing, False

        insert_payload: dict[str, Any] = {
            "title": canon.title,
            "abstract": canon.abstract,
            "authors": authors_payload,
            "venue": canon.venue,
            "published_at": canon.published_at.isoformat() if canon.published_at else None,
            "doi": canon.doi,
            "arxiv_id": canon.arxiv_id,
            "pmid": canon.pmid,
            "openalex_id": canon.openalex_id,
            "s2_paper_id": canon.s2_paper_id,
            "oa_url": canon.oa_url,
            "title_fingerprint": canon.title_fingerprint or None,
            "metadata": canon.metadata or {},
        }
        if embedding is not None:
            insert_payload["embedding"] = _serialize_vector(embedding)
        resp = self.client.table("works").insert(insert_payload).execute()
        return (resp.data or [insert_payload])[0], True

    def get_work(self, work_id: str) -> dict[str, Any] | None:
        """Fetch a canonical work by ID."""
        resp = self.client.table("works").select("*").eq("id", work_id).limit(1).execute()
        rows = resp.data or []
        return rows[0] if rows else None

    def update_work_metadata(
        self,
        work_id: str,
        work: NormalizedWork,
        embedding: list[float] | None = None,
    ) -> dict[str, Any]:
        """Update an existing canonical work row with fetched metadata and optional embedding.

        Preserves existing non-null identifiers, replaces placeholder 'Seed paper (...)'
        titles with the fetched real title, computes title_fingerprint if missing, and
        returns the updated row dict.
        """
        existing = self.get_work(work_id)
        if existing is None:
            raise ValueError(f"Work {work_id} not found")

        canon = canonicalize_work(work)
        updates: dict[str, Any] = {}

        existing_title = str(existing.get("title") or "").strip()
        is_placeholder_title = not existing_title or existing_title.startswith("Seed paper (")
        if canon.title and is_placeholder_title and not canon.title.startswith("Seed paper ("):
            updates["title"] = canon.title
            if canon.title_fingerprint:
                updates["title_fingerprint"] = canon.title_fingerprint

        if not existing.get("title_fingerprint") and "title_fingerprint" not in updates:
            fp = canon.title_fingerprint or compute_title_fingerprint(
                updates.get("title") or existing_title
            )
            if fp:
                updates["title_fingerprint"] = fp

        for field in (
            "doi",
            "arxiv_id",
            "pmid",
            "openalex_id",
            "s2_paper_id",
            "oa_url",
            "venue",
        ):
            new_val = getattr(canon, field)
            if new_val and not existing.get(field):
                updates[field] = new_val

        if canon.published_at and not existing.get("published_at"):
            updates["published_at"] = canon.published_at.isoformat()

        if canon.abstract and (
            not existing.get("abstract")
            or len(canon.abstract) > len(str(existing.get("abstract")))
        ):
            updates["abstract"] = canon.abstract

        authors_payload = [a.model_dump(exclude_none=True) for a in canon.authors]
        if authors_payload and not existing.get("authors"):
            updates["authors"] = authors_payload

        if embedding is not None:
            updates["embedding"] = _serialize_vector(embedding)

        if canon.metadata:
            merged_meta = dict(existing.get("metadata") or {})
            for key, val in canon.metadata.items():
                if val is not None and key not in merged_meta:
                    merged_meta[key] = val
            if merged_meta != (existing.get("metadata") or {}):
                updates["metadata"] = merged_meta

        if updates:
            resp = (
                self.client.table("works")
                .update(updates)
                .eq("id", work_id)
                .execute()
            )
            row = (resp.data or [None])[0]
            return row if row is not None else {**existing, **updates}
        return existing

    def update_work_fulltext(
        self,
        work_id: str,
        fulltext_source: str,
        storage_path: str | None,
    ) -> None:
        """Update fulltext_source and fulltext_storage_path for a canonical work."""
        self.client.table("works").update(
            {
                "fulltext_source": fulltext_source,
                "fulltext_storage_path": storage_path,
            }
        ).eq("id", work_id).execute()

    def record_work_fulltext_match(self, work_id: str, match: dict[str, Any]) -> None:
        """Merge fulltext_match verification metadata into works.metadata."""
        existing = self.get_work(work_id)
        merged_meta = dict((existing or {}).get("metadata") or {})
        merged_meta["fulltext_match"] = match
        self.client.table("works").update({"metadata": merged_meta}).eq("id", work_id).execute()

    def list_area_candidates(
        self,
        area_id: str,
        decision: str | None = None,
    ) -> list[dict[str, Any]]:
        """List candidates for an area including the joined canonical work under 'works'."""
        page_size = 1000
        all_rows: list[dict[str, Any]] = []
        offset = 0
        while True:
            query = (
                self.client.table("area_candidates")
                .select("*, works(*)")
                .eq("area_id", area_id)
            )
            if decision is not None:
                query = query.eq("decision", decision)
            if callable(getattr(query, "order", None)):
                query = query.order("id")
            if not callable(getattr(query, "range", None)):
                resp = query.execute()
                return list(resp.data or [])
            resp = query.range(offset, offset + page_size - 1).execute()
            batch = list(resp.data or [])
            all_rows.extend(batch)
            if len(batch) < page_size:
                break
            offset += page_size
        return all_rows

    def upsert_area_candidate(
        self,
        area_id: str,
        work_id: str,
        scan_run_id: str | None,
        channels: list[str],
        relevance_score: float,
        match_rationale: str,
        tldr: str,
        is_seed: bool = False,
        decision: str = "pending",
        exclude_reason: str | None = None,
        decided_at: str | None = None,
    ) -> dict[str, Any]:
        """Upsert a candidate row in area_candidates scoped to (area_id, work_id)."""
        payload: dict[str, Any] = {
            "area_id": area_id,
            "work_id": work_id,
            "scan_run_id": scan_run_id,
            "discovery_channels": sorted(set(channels)),
            "relevance_score": _clamp_score(relevance_score),
            "match_rationale": match_rationale,
            "tldr": tldr,
            "is_seed": is_seed,
            "decision": decision,
        }
        if exclude_reason is not None:
            payload["exclude_reason"] = exclude_reason
        if decided_at is not None:
            payload["decided_at"] = decided_at
        resp = (
            self.client.table("area_candidates")
            .upsert(payload, on_conflict="area_id,work_id")
            .execute()
        )
        return (resp.data or [payload])[0]

    def list_included_pending_analysis(
        self,
        area_id: str | None = None,
        limit: int = 20,
        force_work_id: str | None = None,
    ) -> list[dict[str, Any]]:
        """Return included area candidates needing deep analysis."""
        query = (
            self.client.table("area_candidates")
            .select("area_id, work_id, priority, is_seed, scientific_areas(*), works(*)")
            .eq("decision", "included")
        )
        if area_id is not None:
            query = query.eq("area_id", area_id)
        if force_work_id is not None:
            query = query.eq("work_id", force_work_id)
        resp = query.execute()
        candidates = list(resp.data or [])
        candidates.sort(
            key=lambda row: 0 if (row.get("priority") == 1 or bool(row.get("is_seed"))) else 1
        )

        completed_pairs: set[tuple[str, str]] = set()
        if force_work_id is None and candidates:
            analyses_query = (
                self.client.table("paper_analyses")
                .select("area_id, work_id, status")
                .eq("status", "completed")
            )
            if area_id is not None:
                analyses_query = analyses_query.eq("area_id", area_id)
            analyses_resp = analyses_query.execute()
            for row in analyses_resp.data or []:
                completed_pairs.add((str(row["area_id"]), str(row["work_id"])))

        items: list[dict[str, Any]] = []
        for row in candidates:
            aid = str(row["area_id"])
            wid = str(row["work_id"])
            if force_work_id is None and (aid, wid) in completed_pairs:
                continue
            area_obj = row.get("area") or row.get("scientific_areas") or {}
            work_obj = row.get("work") or row.get("works") or {}
            items.append(
                {
                    "area_id": aid,
                    "work_id": wid,
                    "area": area_obj,
                    "work": work_obj,
                }
            )
            if len(items) >= limit:
                break
        return items

    def list_included_missing_fulltext(
        self,
        area_id: str | None = None,
        work_id: str | None = None,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        """Return deduplicated included works missing full text (or a specific work_id)."""
        if limit <= 0:
            return []
        query = (
            self.client.table("area_candidates")
            .select("area_id, work_id, priority, is_seed, works(*)")
            .eq("decision", "included")
        )
        if area_id is not None:
            query = query.eq("area_id", area_id)
        if work_id is not None:
            query = query.eq("work_id", work_id)
        resp = query.execute()
        candidates = list(resp.data or [])
        candidates.sort(
            key=lambda row: 0 if (row.get("priority") == 1 or bool(row.get("is_seed"))) else 1
        )

        grouped: dict[str, dict[str, Any]] = {}
        order: list[str] = []
        for row in candidates:
            aid = str(row.get("area_id") or "")
            wid = str(row.get("work_id") or "")
            if not wid:
                continue
            work_obj = row.get("work") or row.get("works") or {}
            if work_id is None:
                storage_path = work_obj.get("fulltext_storage_path")
                source = work_obj.get("fulltext_source")
                has_fulltext = bool(storage_path) and source not in (None, "", "none")
                if has_fulltext:
                    continue

            if wid not in grouped:
                if len(order) >= limit:
                    continue
                grouped[wid] = {
                    "work_id": wid,
                    "area_ids": [],
                    "work": work_obj,
                }
                order.append(wid)
            elif not grouped[wid]["work"] and work_obj:
                grouped[wid]["work"] = work_obj

            if aid and aid not in grouped[wid]["area_ids"]:
                grouped[wid]["area_ids"].append(aid)

        return [grouped[wid] for wid in order]

    def upsert_paper_analysis(
        self,
        area_id: str,
        work_id: str,
        payload: dict[str, Any],
    ) -> dict[str, Any]:
        """Upsert a row in paper_analyses keyed by (area_id, work_id)."""
        row = {**payload, "area_id": area_id, "work_id": work_id}
        resp = (
            self.client.table("paper_analyses")
            .upsert(row, on_conflict="area_id,work_id")
            .execute()
        )
        return (resp.data or [row])[0]

    def match_area_included_works(
        self,
        area_id: str,
        query_embedding: list[float],
        exclude_work_id: str | None = None,
        match_count: int = 8,
    ) -> list[dict[str, Any]]:
        """Invoke the match_area_included_works Postgres RPC."""
        params: dict[str, Any] = {
            "p_area_id": area_id,
            "p_query_embedding": _serialize_vector(query_embedding),
            "p_exclude_work_id": exclude_work_id,
            "p_match_count": match_count,
        }
        resp = self.client.rpc("match_area_included_works", params).execute()
        return list(resp.data or [])

    def save_paper_relations(
        self,
        area_id: str,
        source_work_id: str,
        relations: list[PaperRelationOutput],
    ) -> list[dict[str, Any]]:
        """Persist directed paper relations for an area, skipping self-loops."""
        if not relations:
            return []
        deduped: dict[tuple[str, str], dict[str, Any]] = {}
        for rel in relations:
            if not rel.target_work_id or rel.target_work_id == source_work_id:
                continue
            key = (rel.target_work_id, rel.relation_type)
            deduped[key] = {
                "area_id": area_id,
                "source_work_id": source_work_id,
                "target_work_id": rel.target_work_id,
                "relation_type": rel.relation_type,
                "similarity_score": _clamp_score(rel.similarity_score),
                "explanation": rel.explanation,
            }
        rows = list(deduped.values())
        if not rows:
            return []
        resp = (
            self.client.table("paper_relations")
            .upsert(rows, on_conflict="area_id,source_work_id,target_work_id,relation_type")
            .execute()
        )
        return list(resp.data or rows)

    def list_area_questions(self, area_id: str) -> list[dict[str, Any]]:
        """List all living scientific questions for an area."""
        resp = (
            self.client.table("scientific_questions")
            .select("*")
            .eq("area_id", area_id)
            .execute()
        )
        return list(resp.data or [])

    def list_area_extraction_questions(
        self,
        area_id: str,
        active_only: bool = True,
    ) -> list[dict[str, Any]]:
        """List configured per-paper extraction questions for an area."""
        query = (
            self.client.table("area_extraction_questions")
            .select("*")
            .eq("area_id", area_id)
        )
        if active_only:
            query = query.eq("is_active", True)
        resp = query.order("display_order").order("created_at").execute()
        return list(resp.data or [])

    def upsert_paper_question_answers(
        self,
        area_id: str,
        work_id: str,
        answers: list[PaperQuestionAnswerOutput],
    ) -> list[dict[str, Any]]:
        """Upsert structured extraction question answers for (area_id, work_id, question_id)."""
        if not answers:
            return []
        deduped: dict[str, dict[str, Any]] = {}
        for ans in answers:
            qid = str(ans.question_id).strip()
            text = str(ans.answer_text).strip()
            if not qid or not text:
                continue
            deduped[qid] = {
                "area_id": area_id,
                "work_id": work_id,
                "question_id": qid,
                "answer_text": text,
                "confidence": ans.confidence,
                "evidence_quote": ans.evidence_quote,
            }
        rows = list(deduped.values())
        if not rows:
            return []
        resp = (
            self.client.table("paper_question_answers")
            .upsert(rows, on_conflict="area_id,work_id,question_id")
            .execute()
        )
        return list(resp.data or rows)

    def list_area_question_answers(
        self,
        area_id: str,
        work_id: str | None = None,
    ) -> list[dict[str, Any]]:
        """List extracted question answers for an area, optionally filtered to one work."""
        query = (
            self.client.table("paper_question_answers")
            .select("*")
            .eq("area_id", area_id)
        )
        if work_id is not None:
            query = query.eq("work_id", work_id)
        resp = query.execute()
        return list(resp.data or [])

    def list_papers_missing_extraction_answers(
        self,
        area_id: str,
        limit: int = 20,
    ) -> list[dict[str, Any]]:
        """Return included papers missing answers for any active extraction question."""
        if limit <= 0:
            return []
        active_questions = self.list_area_extraction_questions(area_id, active_only=True)
        if not active_questions:
            return []

        candidates_resp = (
            self.client.table("area_candidates")
            .select("area_id, work_id, priority, is_seed, scientific_areas(*), works(*)")
            .eq("area_id", area_id)
            .eq("decision", "included")
            .execute()
        )
        candidates = list(candidates_resp.data or [])
        if not candidates:
            return []

        # Prioritize P1 seeds when backfilling newly added extraction questions.
        candidates.sort(
            key=lambda row: 0 if (row.get("priority") == 1 or bool(row.get("is_seed"))) else 1
        )

        existing_answers = self.list_area_question_answers(area_id)
        answered_by_work: dict[str, set[str]] = {}
        for ans in existing_answers:
            wid = str(ans.get("work_id") or "")
            qid = str(ans.get("question_id") or "")
            if wid and qid:
                answered_by_work.setdefault(wid, set()).add(qid)

        analyses_resp = (
            self.client.table("paper_analyses")
            .select("work_id, main_findings_summary, status")
            .eq("area_id", area_id)
            .execute()
        )
        summary_by_work: dict[str, str] = {}
        for row in analyses_resp.data or []:
            wid = str(row.get("work_id") or "")
            summary = str(row.get("main_findings_summary") or "").strip()
            if wid and summary:
                summary_by_work[wid] = summary

        items: list[dict[str, Any]] = []
        for row in candidates:
            aid = str(row["area_id"])
            wid = str(row["work_id"])
            answered = answered_by_work.get(wid, set())
            missing = [q for q in active_questions if str(q.get("id") or "") not in answered]
            if not missing:
                continue
            area_obj = row.get("area") or row.get("scientific_areas") or {}
            work_obj = row.get("work") or row.get("works") or {}
            items.append(
                {
                    "area_id": aid,
                    "work_id": wid,
                    "area": area_obj,
                    "work": work_obj,
                    "missing_questions": missing,
                    "analysis_summary": summary_by_work.get(wid),
                }
            )
            if len(items) >= limit:
                break
        return items

    def list_area_synthesis_questions(
        self,
        area_id: str,
        active_only: bool = True,
    ) -> list[dict[str, Any]]:
        """List area-wide synthesis questions ordered by display_order, created_at."""
        query = (
            self.client.table("area_synthesis_questions")
            .select("*")
            .eq("area_id", area_id)
        )
        if active_only:
            query = query.eq("is_active", True)
        resp = query.order("display_order").order("created_at").execute()
        return list(resp.data or [])

    def save_area_synthesis_answers(
        self,
        area_id: str,
        answers: list[AreaSynthesisAnswerOutput],
        seed_count: int,
        priority2_count: int,
        model_used: str,
    ) -> list[dict[str, Any]]:
        """Insert snapshot rows into area_synthesis_answers."""
        if not answers:
            return []
        rows: list[dict[str, Any]] = []
        for ans in answers:
            qid = str(ans.question_id).strip()
            body = str(ans.answer_markdown).strip()
            if not qid or not body:
                continue
            cited = list(dict.fromkeys(str(w) for w in ans.cited_work_ids if w))
            rows.append(
                {
                    "area_id": area_id,
                    "question_id": qid,
                    "answer_markdown": body,
                    "cited_work_ids": cited,
                    "seed_count": int(seed_count),
                    "priority2_count": int(priority2_count),
                    "model_used": model_used,
                }
            )
        if not rows:
            return []
        resp = self.client.table("area_synthesis_answers").insert(rows).execute()
        return list(resp.data or rows)

    def list_area_paper_relations(self, area_id: str) -> list[dict[str, Any]]:
        """List directed inter-paper relations for an area."""
        resp = (
            self.client.table("paper_relations")
            .select("*")
            .eq("area_id", area_id)
            .execute()
        )
        return list(resp.data or [])

    def list_latest_area_synthesis_answers(self, area_id: str) -> list[dict[str, Any]]:
        """Return the latest synthesis answer snapshot per question_id for an area."""
        query = (
            self.client.table("area_synthesis_answers")
            .select("*")
            .eq("area_id", area_id)
        )
        if callable(getattr(query, "order", None)):
            query = query.order("generated_at", desc=True)
        resp = query.execute()
        rows = list(resp.data or [])
        rows.sort(key=lambda r: str(r.get("generated_at") or ""), reverse=True)
        latest: dict[str, dict[str, Any]] = {}
        for row in rows:
            qid = str(row.get("question_id") or "").strip()
            if qid and qid not in latest:
                latest[qid] = row
        return list(latest.values())

    def list_area_excluded_boundaries(
        self,
        area_id: str,
        limit: int = 20,
    ) -> list[dict[str, Any]]:
        """List manually excluded papers for negative boundary memory."""
        if limit <= 0:
            return []
        resp = (
            self.client.table("area_candidates")
            .select(
                "area_id, work_id, exclude_reason, decided_at, "
                "works(id, title, abstract, published_at, venue)"
            )
            .eq("area_id", area_id)
            .eq("decision", "excluded")
            .execute()
        )
        rows = [
            row
            for row in (resp.data or [])
            if row.get("exclude_reason") != "auto_declined_low_match"
        ]
        rows.sort(key=lambda r: str(r.get("decided_at") or ""), reverse=True)
        return rows[:limit]

    def list_area_question_evidence(self, area_id: str) -> list[dict[str, Any]]:
        """List all question_evidence rows for an area (joined with work dates)."""
        resp = (
            self.client.table("question_evidence")
            .select("*, works(id, title, published_at)")
            .eq("area_id", area_id)
            .execute()
        )
        return list(resp.data or [])

    def list_area_question_lineage(self, area_id: str) -> list[dict[str, Any]]:
        """List all question_lineage DAG edges for an area."""
        resp = (
            self.client.table("question_lineage")
            .select("*")
            .eq("area_id", area_id)
            .execute()
        )
        return list(resp.data or [])

    def list_area_included_with_details(self, area_id: str) -> list[dict[str, Any]]:
        """Return included candidates with priority, is_seed, work, analysis, and answers."""
        candidates_resp = (
            self.client.table("area_candidates")
            .select(
                "area_id, work_id, priority, is_seed, decision, tldr, relevance_score, "
                "discovered_at, decided_at, works(*)"
            )
            .eq("area_id", area_id)
            .eq("decision", "included")
            .execute()
        )
        candidates = list(candidates_resp.data or [])
        if not candidates:
            return []

        analyses_resp = (
            self.client.table("paper_analyses")
            .select("*")
            .eq("area_id", area_id)
            .execute()
        )
        analyses_by_work: dict[str, dict[str, Any]] = {}
        for row in analyses_resp.data or []:
            wid = str(row.get("work_id") or "")
            if wid:
                analyses_by_work[wid] = row

        answers_by_work: dict[str, list[dict[str, Any]]] = {}
        for ans in self.list_area_question_answers(area_id):
            wid = str(ans.get("work_id") or "")
            if wid:
                answers_by_work.setdefault(wid, []).append(ans)

        items: list[dict[str, Any]] = []
        for row in candidates:
            wid = str(row["work_id"])
            is_seed = bool(row.get("is_seed"))
            raw_priority = row.get("priority")
            priority = 1 if (is_seed or raw_priority == 1) else 2
            work_obj = row.get("work") or row.get("works") or {}
            items.append(
                {
                    "area_id": str(row["area_id"]),
                    "work_id": wid,
                    "priority": priority,
                    "is_seed": is_seed or priority == 1,
                    "work": work_obj,
                    "analysis": analyses_by_work.get(wid),
                    "answers": answers_by_work.get(wid, []),
                    "tldr": row.get("tldr"),
                    "relevance_score": row.get("relevance_score"),
                    "discovered_at": row.get("discovered_at"),
                    "decided_at": row.get("decided_at"),
                }
            )
        return items

    def _get_question(self, area_id: str, question_id: str) -> dict[str, Any] | None:
        resp = (
            self.client.table("scientific_questions")
            .select("*")
            .eq("id", question_id)
            .eq("area_id", area_id)
            .limit(1)
            .execute()
        )
        rows = resp.data or []
        return rows[0] if rows else None

    def _safe_embed(
        self,
        text: str,
        embed_fn: Callable[[str], list[float]] | None,
    ) -> list[float] | None:
        if embed_fn is None:
            return None
        try:
            return _serialize_vector(embed_fn(text))
        except Exception as exc:
            logger.warning("Failed to embed question text: %s", exc)
            return None

    def _record_question_event(
        self,
        *,
        question_id: str,
        area_id: str,
        work_id: str | None = None,
        event_type: str,
        summary: str,
        previous_text: str | None = None,
        new_text: str | None = None,
    ) -> None:
        self.client.table("question_events").insert(
            {
                "question_id": question_id,
                "area_id": area_id,
                "work_id": work_id,
                "event_type": event_type,
                "summary": summary,
                "previous_text": previous_text,
                "new_text": new_text,
            }
        ).execute()

    def _upsert_question_evidence(
        self,
        *,
        question_id: str,
        area_id: str,
        links: list[EvidenceLinkOutput],
    ) -> None:
        if not links:
            return
        now_iso = _utc_now_iso()
        deduped: dict[tuple[str, str], dict[str, Any]] = {}
        for link in links:
            key = (link.work_id, link.evidence_role)
            deduped[key] = {
                "question_id": question_id,
                "area_id": area_id,
                "work_id": link.work_id,
                "evidence_role": link.evidence_role,
                "polarity": link.polarity,
                "confidence": _clamp_score(link.confidence),
                "finding_note": link.finding_note,
                "updated_at": now_iso,
            }
        rows = list(deduped.values())
        if not rows:
            return
        (
            self.client.table("question_evidence")
            .upsert(rows, on_conflict="question_id,work_id,evidence_role")
            .execute()
        )

    def _upsert_question_lineage(
        self,
        *,
        area_id: str,
        parent_question_id: str,
        child_question_id: str,
        relation_type: str,
        rationale: str | None = None,
    ) -> None:
        if not parent_question_id or not child_question_id:
            return
        if parent_question_id == child_question_id:
            return
        row = {
            "area_id": area_id,
            "parent_question_id": parent_question_id,
            "child_question_id": child_question_id,
            "relation_type": relation_type,
            "rationale": rationale,
        }
        (
            self.client.table("question_lineage")
            .upsert(row, on_conflict="parent_question_id,child_question_id")
            .execute()
        )

    def _list_question_evidence_for_question(
        self,
        area_id: str,
        question_id: str,
    ) -> list[dict[str, Any]]:
        resp = (
            self.client.table("question_evidence")
            .select("*")
            .eq("area_id", area_id)
            .eq("question_id", question_id)
            .execute()
        )
        return list(resp.data or [])

    def _insert_question_row(
        self,
        *,
        area_id: str,
        question_text: str,
        rationale: str | None,
        status: str,
        momentum_score: float,
        extra_fields: dict[str, Any],
        embed_fn: Callable[[str], list[float]] | None,
    ) -> tuple[dict[str, Any], list[float] | None]:
        payload: dict[str, Any] = {
            "area_id": area_id,
            "question_text": question_text,
            "rationale": rationale,
            "status": status,
            "momentum_score": momentum_score,
            **extra_fields,
        }
        vec = self._safe_embed(question_text, embed_fn)
        if vec is not None:
            payload["embedding"] = vec
        resp = self.client.table("scientific_questions").insert(payload).execute()
        row = (resp.data or [payload])[0]
        return row, vec

    def _distinct_valid_evidence_work_ids(
        self,
        links: list[EvidenceLinkOutput],
        effective_work_id: str | None,
        valid_work_ids: set[str] | None,
    ) -> set[str]:
        work_ids = {link.work_id for link in links if link.work_id}
        if effective_work_id and (
            valid_work_ids is None or effective_work_id in valid_work_ids
        ):
            work_ids.add(effective_work_id)
        return work_ids

    def _recompute_momentum_and_govern_cap(
        self,
        area_id: str,
        *,
        work_published_dates: dict[str, str | date | None] | None = None,
        max_active_questions: int = _MAX_ACTIVE_QUESTIONS_DEFAULT,
    ) -> list[dict[str, Any]]:
        all_questions = self.list_area_questions(area_id)
        active = [
            q for q in all_questions if str(q.get("status") or "") in _ACTIVE_QUESTION_STATUSES
        ]
        if not active:
            return []

        pub_dates: dict[str, date] = {}
        for wid, raw_dt in (work_published_dates or {}).items():
            parsed = _parse_date(raw_dt)
            if parsed is not None:
                pub_dates[str(wid)] = parsed

        evidence_by_q: dict[str, list[dict[str, Any]]] = {}
        for ev in self.list_area_question_evidence(area_id):
            qid = str(ev.get("question_id") or "")
            if qid:
                evidence_by_q.setdefault(qid, []).append(ev)

        today = datetime.now(UTC).date()
        scored: list[tuple[dict[str, Any], float]] = []
        for q in active:
            qid = str(q.get("id") or "")
            if not qid:
                continue
            new_score = _compute_momentum_score(
                q,
                evidence_by_q.get(qid, []),
                pub_dates,
                today,
            )
            scored.append((q, new_score))
            if abs(float(q.get("momentum_score") or 0.0) - new_score) > 1e-6:
                (
                    self.client.table("scientific_questions")
                    .update({"momentum_score": new_score})
                    .eq("id", qid)
                    .eq("area_id", area_id)
                    .execute()
                )
                q["momentum_score"] = new_score

        archived: list[dict[str, Any]] = []
        if len(scored) > max_active_questions:
            overflow = len(scored) - max_active_questions
            unpinned = [
                (q, score) for q, score in scored if not bool(q.get("is_pinned"))
            ]
            unpinned.sort(
                key=lambda pair: (
                    pair[1],
                    str(pair[0].get("created_at") or ""),
                    str(pair[0].get("id") or ""),
                )
            )
            for q, score in unpinned[:overflow]:
                qid = str(q["id"])
                (
                    self.client.table("scientific_questions")
                    .update({"status": "archived"})
                    .eq("id", qid)
                    .eq("area_id", area_id)
                    .execute()
                )
                q["status"] = "archived"
                self._record_question_event(
                    question_id=qid,
                    area_id=area_id,
                    work_id=None,
                    event_type="archived",
                    summary=(
                        f"Auto-archived to enforce portfolio cap of {max_active_questions} "
                        f"active questions (momentum_score={score:.3f})."
                    ),
                    previous_text=q.get("question_text"),
                    new_text=q.get("question_text"),
                )
                archived.append(q)
        return archived

    def apply_question_mutations(
        self,
        area_id: str,
        work_id: str | None = None,
        mutations: list[QuestionMutation] | None = None,
        embed_fn: Callable[[str], list[float]] | None = None,
        *,
        valid_work_ids: set[str] | None = None,
        work_published_dates: dict[str, str | date | None] | None = None,
        work_embeddings: dict[str, list[float]] | None = None,
        max_active_questions: int = _MAX_ACTIVE_QUESTIONS_DEFAULT,
    ) -> list[dict[str, Any]]:
        """Apply validated DAG question mutations, recompute momentum, and enforce active cap."""
        muts = list(mutations or [])
        if not muts:
            return []

        require_two_works = valid_work_ids is not None and len(valid_work_ids) >= 2
        updated_questions: list[dict[str, Any]] = []

        for mut in muts:
            action = mut.action
            raw_supporting = (
                mut.supporting_work_id.strip()
                if isinstance(mut.supporting_work_id, str)
                else ""
            )
            effective_work_id = (
                raw_supporting
                if raw_supporting
                and (valid_work_ids is None or raw_supporting in valid_work_ids)
                else work_id
            )
            if effective_work_id is not None and (
                valid_work_ids is not None and effective_work_id not in valid_work_ids
            ):
                effective_work_id = None

            valid_links = _filter_evidence_links(mut.evidence_links, valid_work_ids)
            if (
                effective_work_id
                and mut.summary.strip()
                and not any(link.work_id == effective_work_id for link in valid_links)
            ):
                default_role = (
                    "resolves"
                    if action == "resolve"
                    else (
                        "partially_addresses"
                        if action == "partially_address"
                        else ("motivates" if action == "create" else "supports")
                    )
                )
                valid_links.append(
                    EvidenceLinkOutput(
                        work_id=effective_work_id,
                        evidence_role=default_role,
                        polarity="supporting",
                        confidence=0.8,
                        finding_note=mut.summary.strip(),
                    )
                )

            if action == "create":
                distinct_wids = self._distinct_valid_evidence_work_ids(
                    valid_links, effective_work_id, valid_work_ids
                )
                if require_two_works and len(distinct_wids) < 2:
                    logger.warning(
                        "Skipping create mutation %r in area %s: requires >=2 distinct valid "
                        "work_ids (got %d).",
                        mut.question_text,
                        area_id,
                        len(distinct_wids),
                    )
                    continue
                extra = _extract_v2_fields(mut)
                row, _ = self._insert_question_row(
                    area_id=area_id,
                    question_text=mut.question_text,
                    rationale=mut.rationale,
                    status="open",
                    momentum_score=1.0,
                    extra_fields=extra,
                    embed_fn=embed_fn,
                )
                if row.get("id"):
                    self._upsert_question_evidence(
                        question_id=row["id"], area_id=area_id, links=valid_links
                    )
                    self._record_question_event(
                        question_id=row["id"],
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="created",
                        summary=mut.summary or mut.question_text,
                        new_text=mut.question_text,
                    )
                updated_questions.append(row)
                continue

            if action == "bridge":
                parent_ids = list(
                    dict.fromkeys(
                        str(pid).strip() for pid in mut.parent_question_ids if str(pid).strip()
                    )
                )
                if len(parent_ids) < 2:
                    logger.warning(
                        "Skipping bridge mutation in area %s: requires 2 active parents.",
                        area_id,
                    )
                    continue
                if not _is_valid_bridge_recipe(mut.bridge_recipe):
                    logger.warning(
                        "Skipping bridge mutation in area %s: missing/empty bridge_recipe.",
                        area_id,
                    )
                    continue
                parents = [self._get_question(area_id, pid) for pid in parent_ids[:2]]
                if any(
                    p is None or str(p.get("status") or "") not in _ACTIVE_QUESTION_STATUSES
                    for p in parents
                ):
                    logger.warning(
                        "Skipping bridge mutation in area %s: parents must both exist and be "
                        "active.",
                        area_id,
                    )
                    continue
                distinct_wids = self._distinct_valid_evidence_work_ids(
                    valid_links, effective_work_id, valid_work_ids
                )
                if require_two_works and len(distinct_wids) < 2:
                    logger.warning(
                        "Skipping bridge mutation in area %s: requires >=2 distinct valid "
                        "work_ids (got %d).",
                        area_id,
                        len(distinct_wids),
                    )
                    continue
                extra = _extract_v2_fields(mut)
                extra["archetype"] = "pareto_bridge"
                extra["tier_profile"] = "t1_t2_bridge"
                extra["bridge_recipe"] = (
                    mut.bridge_recipe.model_dump() if mut.bridge_recipe else None
                )
                row, _ = self._insert_question_row(
                    area_id=area_id,
                    question_text=mut.question_text,
                    rationale=mut.rationale,
                    status="open",
                    momentum_score=1.0,
                    extra_fields=extra,
                    embed_fn=embed_fn,
                )
                child_id = row.get("id")
                if child_id:
                    for p in parents:
                        assert p is not None
                        self._upsert_question_lineage(
                            area_id=area_id,
                            parent_question_id=str(p["id"]),
                            child_question_id=str(child_id),
                            relation_type="bridged_into",
                            rationale=mut.summary or mut.rationale,
                        )
                    self._upsert_question_evidence(
                        question_id=str(child_id), area_id=area_id, links=valid_links
                    )
                    self._record_question_event(
                        question_id=str(child_id),
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="bridged",
                        summary=mut.summary or f"Bridged {parent_ids[0]} and {parent_ids[1]}.",
                        new_text=mut.question_text,
                    )
                updated_questions.append(row)
                continue

            if action == "split":
                if not mut.question_id or len(mut.children) < 2:
                    logger.warning(
                        "Skipping split mutation in area %s: requires parent question_id "
                        "and >=2 children.",
                        area_id,
                    )
                    continue
                parent = self._get_question(area_id, mut.question_id)
                if parent is None:
                    logger.warning(
                        "Skipping split mutation in area %s: parent %s not found.",
                        area_id,
                        mut.question_id,
                    )
                    continue
                parent_id = str(parent["id"])
                parent_evidence = self._list_question_evidence_for_question(area_id, parent_id)
                (
                    self.client.table("scientific_questions")
                    .update({"status": "split"})
                    .eq("id", parent_id)
                    .eq("area_id", area_id)
                    .execute()
                )
                parent["status"] = "split"
                child_rows: list[dict[str, Any]] = []
                child_vecs: list[list[float] | None] = []
                assigned_work_ids: set[str] = set()
                for spec in mut.children:
                    child_extra = _extract_v2_fields(spec)
                    child_links = _filter_evidence_links(spec.evidence_links, valid_work_ids)
                    child_row, child_vec = self._insert_question_row(
                        area_id=area_id,
                        question_text=spec.question_text,
                        rationale=spec.rationale or mut.rationale,
                        status="open",
                        momentum_score=1.0,
                        extra_fields=child_extra,
                        embed_fn=embed_fn,
                    )
                    if child_vec is None:
                        child_vec = parse_vector(child_row.get("embedding"))
                    child_rows.append(child_row)
                    child_vecs.append(child_vec)
                    cid = child_row.get("id")
                    if cid:
                        self._upsert_question_lineage(
                            area_id=area_id,
                            parent_question_id=parent_id,
                            child_question_id=str(cid),
                            relation_type="split_into",
                            rationale=mut.summary or spec.rationale,
                        )
                        self._upsert_question_evidence(
                            question_id=str(cid), area_id=area_id, links=child_links
                        )
                        for link in child_links:
                            assigned_work_ids.add(link.work_id)
                        self._record_question_event(
                            question_id=str(cid),
                            area_id=area_id,
                            work_id=None,
                            event_type="created",
                            summary=mut.summary or f"Split from {parent_id}.",
                            previous_text=parent.get("question_text"),
                            new_text=spec.question_text,
                        )
                    updated_questions.append(child_row)

                # Losslessly attach any orphaned parent evidence to closest-embedding child.
                explicit_assigned_work_ids = set(assigned_work_ids)
                orphan_child_by_work: dict[str, int] = {}
                for pev in parent_evidence:
                    pwid = str(pev.get("work_id") or "").strip()
                    if not pwid or pwid in explicit_assigned_work_ids or not child_rows:
                        continue
                    if pwid in orphan_child_by_work:
                        best_idx = orphan_child_by_work[pwid]
                    else:
                        best_idx = 0
                        ev_vec = (work_embeddings or {}).get(pwid)
                        if ev_vec is None and pev.get("finding_note"):
                            ev_vec = self._safe_embed(str(pev["finding_note"]), embed_fn)
                        if ev_vec is not None:
                            best_sim = -1.0
                            for idx, cvec in enumerate(child_vecs):
                                sim = _cosine_similarity(ev_vec, cvec)
                                if sim > best_sim:
                                    best_sim = sim
                                    best_idx = idx
                        orphan_child_by_work[pwid] = best_idx
                    target_child_id = child_rows[best_idx].get("id")
                    if target_child_id:
                        self._upsert_question_evidence(
                            question_id=str(target_child_id),
                            area_id=area_id,
                            links=[
                                EvidenceLinkOutput(
                                    work_id=pwid,
                                    evidence_role=pev.get("evidence_role") or "supports",
                                    polarity=pev.get("polarity") or "supporting",
                                    confidence=_clamp_score(float(pev.get("confidence") or 0.8)),
                                    finding_note=str(
                                        pev.get("finding_note") or "Inherited from split parent."
                                    ),
                                )
                            ],
                        )
                        assigned_work_ids.add(pwid)

                self._record_question_event(
                    question_id=parent_id,
                    area_id=area_id,
                    work_id=effective_work_id,
                    event_type="split",
                    summary=mut.summary or f"Split into {len(child_rows)} sub-questions.",
                    previous_text=parent.get("question_text"),
                    new_text=parent.get("question_text"),
                )
                updated_questions.append(parent)
                continue

            if action == "merge":
                raw_sources = list(mut.source_question_ids)
                if not raw_sources:
                    raw_sources = [
                        *( [mut.question_id] if mut.question_id else [] ),
                        *mut.parent_question_ids,
                    ]
                source_ids = list(
                    dict.fromkeys(str(sid).strip() for sid in raw_sources if str(sid).strip())
                )
                if len(source_ids) < 2:
                    logger.warning(
                        "Skipping merge mutation in area %s: requires >=2 source_question_ids.",
                        area_id,
                    )
                    continue
                source_rows: list[dict[str, Any]] = []
                for sid in source_ids:
                    row = self._get_question(area_id, sid)
                    if row is not None:
                        source_rows.append(row)
                if len(source_rows) < 2:
                    logger.warning(
                        "Skipping merge mutation in area %s: fewer than 2 valid source questions.",
                        area_id,
                    )
                    continue
                survivor = _select_merge_survivor(source_rows)
                if survivor is None:
                    logger.warning(
                        "Blocking merge mutation in area %s: 2+ source questions are pinned.",
                        area_id,
                    )
                    continue
                survivor_id = str(survivor["id"])
                absorbed_rows = [r for r in source_rows if str(r["id"]) != survivor_id]
                prev_survivor_text = survivor.get("question_text")
                survivor_updates: dict[str, Any] = _extract_v2_fields(mut)
                if mut.question_text.strip():
                    survivor_updates["question_text"] = mut.question_text.strip()
                    vec = self._safe_embed(mut.question_text.strip(), embed_fn)
                    if vec is not None:
                        survivor_updates["embedding"] = vec
                if mut.rationale:
                    survivor_updates["rationale"] = mut.rationale
                if survivor_updates:
                    resp = (
                        self.client.table("scientific_questions")
                        .update(survivor_updates)
                        .eq("id", survivor_id)
                        .eq("area_id", area_id)
                        .execute()
                    )
                    updated_surv = (resp.data or [None])[0]
                    survivor = (
                        updated_surv
                        if updated_surv is not None
                        else {**survivor, **survivor_updates}
                    )

                # Seed absorbed historical evidence first so fresh mutation links win on refresh.
                merged_links: list[EvidenceLinkOutput] = []
                for abs_row in absorbed_rows:
                    abs_id = str(abs_row["id"])
                    for ev in self._list_question_evidence_for_question(area_id, abs_id):
                        ev_wid = str(ev.get("work_id") or "").strip()
                        if not ev_wid:
                            continue
                        merged_links.append(
                            EvidenceLinkOutput(
                                work_id=ev_wid,
                                evidence_role=ev.get("evidence_role") or "supports",
                                polarity=ev.get("polarity") or "supporting",
                                confidence=_clamp_score(float(ev.get("confidence") or 0.8)),
                                finding_note=str(
                                    ev.get("finding_note") or "Merged from absorbed question."
                                ),
                            )
                        )
                    (
                        self.client.table("scientific_questions")
                        .update({"status": "merged"})
                        .eq("id", abs_id)
                        .eq("area_id", area_id)
                        .execute()
                    )
                    abs_row["status"] = "merged"
                    self._upsert_question_lineage(
                        area_id=area_id,
                        parent_question_id=abs_id,
                        child_question_id=survivor_id,
                        relation_type="merged_into",
                        rationale=mut.summary or f"Merged into {survivor_id}.",
                    )
                    self._record_question_event(
                        question_id=abs_id,
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="merged",
                        summary=mut.summary or f"Merged into {survivor_id}.",
                        previous_text=abs_row.get("question_text"),
                        new_text=survivor.get("question_text"),
                    )

                merged_links.extend(valid_links)
                self._upsert_question_evidence(
                    question_id=survivor_id, area_id=area_id, links=merged_links
                )
                self._record_question_event(
                    question_id=survivor_id,
                    area_id=area_id,
                    work_id=effective_work_id,
                    event_type="merged",
                    summary=mut.summary
                    or f"Absorbed {', '.join(str(r['id']) for r in absorbed_rows)}.",
                    previous_text=prev_survivor_text,
                    new_text=survivor.get("question_text"),
                )
                updated_questions.append(survivor)
                continue

            if action == "branch":
                parent = (
                    self._get_question(area_id, mut.question_id)
                    if mut.question_id
                    else None
                )
                branch_specs: list[tuple[str, str | None, dict[str, Any], list[EvidenceLinkOutput]]]
                if mut.children:
                    branch_specs = [
                        (
                            spec.question_text,
                            spec.rationale or mut.rationale,
                            _extract_v2_fields(spec),
                            _filter_evidence_links(spec.evidence_links, valid_work_ids),
                        )
                        for spec in mut.children
                    ]
                else:
                    branch_specs = [
                        (mut.question_text, mut.rationale, _extract_v2_fields(mut), valid_links)
                    ]
                for b_text, b_rat, b_extra, b_links in branch_specs:
                    row, _ = self._insert_question_row(
                        area_id=area_id,
                        question_text=b_text,
                        rationale=b_rat,
                        status="open",
                        momentum_score=1.0,
                        extra_fields=b_extra,
                        embed_fn=embed_fn,
                    )
                    cid = row.get("id")
                    if cid:
                        if parent and parent.get("id"):
                            self._upsert_question_lineage(
                                area_id=area_id,
                                parent_question_id=str(parent["id"]),
                                child_question_id=str(cid),
                                relation_type="branched_into",
                                rationale=mut.summary or b_rat,
                            )
                        self._upsert_question_evidence(
                            question_id=str(cid), area_id=area_id, links=b_links
                        )
                        self._record_question_event(
                            question_id=str(cid),
                            area_id=area_id,
                            work_id=effective_work_id,
                            event_type="branched",
                            summary=mut.summary or b_text,
                            previous_text=parent.get("question_text") if parent else None,
                            new_text=b_text,
                        )
                    updated_questions.append(row)
                continue

            existing = (
                self._get_question(area_id, mut.question_id)
                if mut.question_id
                else None
            )
            if action == "archive":
                if existing is None:
                    logger.warning(
                        "Skipping archive mutation in area %s: question %s not found.",
                        area_id,
                        mut.question_id,
                    )
                    continue
                if bool(existing.get("is_pinned")):
                    logger.warning(
                        "Blocking archive mutation on pinned question %s in area %s.",
                        existing["id"],
                        area_id,
                    )
                    continue
                resp = (
                    self.client.table("scientific_questions")
                    .update({"status": "archived"})
                    .eq("id", existing["id"])
                    .eq("area_id", area_id)
                    .execute()
                )
                row = (resp.data or [None])[0]
                result_row = row if row is not None else {**existing, "status": "archived"}
                self._record_question_event(
                    question_id=existing["id"],
                    area_id=area_id,
                    work_id=effective_work_id,
                    event_type="archived",
                    summary=mut.summary or "Archived question.",
                    previous_text=existing.get("question_text"),
                    new_text=existing.get("question_text"),
                )
                updated_questions.append(result_row)
                continue

            if existing is None:
                # Gracefully create if model referenced an unknown question_id
                distinct_wids = self._distinct_valid_evidence_work_ids(
                    valid_links, effective_work_id, valid_work_ids
                )
                if require_two_works and len(distinct_wids) < 2:
                    logger.warning(
                        "Skipping fallback create for unknown question_id %s in area %s: "
                        "requires >=2 distinct valid work_ids (got %d).",
                        mut.question_id,
                        area_id,
                        len(distinct_wids),
                    )
                    continue
                extra = _extract_v2_fields(mut)
                row, _ = self._insert_question_row(
                    area_id=area_id,
                    question_text=mut.question_text,
                    rationale=mut.rationale,
                    status="partially_addressed"
                    if action == "partially_address"
                    else ("resolved" if action == "resolve" else "open"),
                    momentum_score=1.0,
                    extra_fields=extra,
                    embed_fn=embed_fn,
                )
                if row.get("id"):
                    self._upsert_question_evidence(
                        question_id=row["id"], area_id=area_id, links=valid_links
                    )
                    self._record_question_event(
                        question_id=row["id"],
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="created",
                        summary=mut.summary or mut.question_text,
                        new_text=mut.question_text,
                    )
                updated_questions.append(row)
                continue

            prev_text = existing.get("question_text")
            current_momentum = float(existing.get("momentum_score") or 0.0)
            updates: dict[str, Any] = _extract_v2_fields(mut)
            event_type = "evidence_added"

            if action == "refine":
                if mut.question_text.strip():
                    updates["question_text"] = mut.question_text.strip()
                    vec = self._safe_embed(mut.question_text.strip(), embed_fn)
                    if vec is not None:
                        updates["embedding"] = vec
                if mut.rationale:
                    updates["rationale"] = mut.rationale
                updates["momentum_score"] = current_momentum + 1.0
                event_type = "refined"
            elif action == "add_evidence":
                updates["momentum_score"] = current_momentum + 1.0
                if existing.get("status") == "open":
                    updates["status"] = "active"
                event_type = "evidence_added"
            elif action == "partially_address":
                updates["status"] = "partially_addressed"
                updates["momentum_score"] = current_momentum + 1.0
                event_type = "partially_addressed"
            elif action == "resolve":
                updates["status"] = "resolved"
                updates["momentum_score"] = current_momentum + 0.5
                event_type = "resolved"

            resp = (
                self.client.table("scientific_questions")
                .update(updates)
                .eq("id", existing["id"])
                .eq("area_id", area_id)
                .execute()
            )
            row = (resp.data or [None])[0]
            result_row = row if row is not None else {**existing, **updates}
            self._upsert_question_evidence(
                question_id=existing["id"], area_id=area_id, links=valid_links
            )
            self._record_question_event(
                question_id=existing["id"],
                area_id=area_id,
                work_id=effective_work_id,
                event_type=event_type,
                summary=mut.summary,
                previous_text=prev_text,
                new_text=updates.get("question_text", prev_text),
            )
            updated_questions.append(result_row)

        self._recompute_momentum_and_govern_cap(
            area_id,
            work_published_dates=work_published_dates,
            max_active_questions=max_active_questions,
        )
        return updated_questions

    def upload_fulltext(self, storage_path: str, content: bytes, content_type: str) -> str:
        """Upload raw PDF or parsed text to the private paper-fulltext bucket."""
        bucket = self.client.storage.from_(STORAGE_BUCKET)
        bucket.upload(
            path=storage_path,
            file=content,
            file_options={"content-type": content_type, "upsert": "true"},
        )
        return storage_path

    def download_fulltext(self, storage_path: str) -> bytes:
        """Download bytes from the private paper-fulltext bucket."""
        bucket = self.client.storage.from_(STORAGE_BUCKET)
        return bytes(bucket.download(storage_path))
