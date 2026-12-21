import json
import logging
from collections.abc import Callable
from datetime import UTC, datetime
from typing import Any

from supabase import create_client

from app.config import Settings
from app.models import (
    AreaSynthesisAnswerOutput,
    NormalizedWork,
    PaperQuestionAnswerOutput,
    PaperRelationOutput,
    QuestionMutation,
)
from app.sources.dedup import canonicalize_work, compute_title_fingerprint, work_identity_keys

logger = logging.getLogger(__name__)

STORAGE_BUCKET = "paper-fulltext"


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
        """Fetch and cache per-user LLM model and prompt overrides."""
        uid = str(user_id or "").strip()
        if not uid:
            return {"models": {}, "prompts": {}}
        if uid in self._llm_settings_cache:
            return self._llm_settings_cache[uid]
        result: dict[str, dict[str, str]] = {"models": {}, "prompts": {}}
        try:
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
        except Exception as exc:
            logger.warning("Failed to load user_llm_settings for %s: %s", uid, exc)
            return {"models": {}, "prompts": {}}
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

    def list_area_included_with_details(self, area_id: str) -> list[dict[str, Any]]:
        """Return included candidates with priority, is_seed, work, analysis, and answers."""
        candidates_resp = (
            self.client.table("area_candidates")
            .select(
                "area_id, work_id, priority, is_seed, decision, tldr, relevance_score, "
                "discovered_at, works(*)"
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

    def apply_question_mutations(
        self,
        area_id: str,
        work_id: str | None = None,
        mutations: list[QuestionMutation] | None = None,
        embed_fn: Callable[[str], list[float]] | None = None,
        *,
        valid_work_ids: set[str] | None = None,
    ) -> list[dict[str, Any]]:
        """Apply atomic question mutations and append audit entries to question_events."""
        updated_questions: list[dict[str, Any]] = []
        for mut in mutations or []:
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

            if action == "create":
                payload: dict[str, Any] = {
                    "area_id": area_id,
                    "question_text": mut.question_text,
                    "rationale": mut.rationale,
                    "status": "open",
                    "momentum_score": 1.0,
                }
                vec = self._safe_embed(mut.question_text, embed_fn)
                if vec is not None:
                    payload["embedding"] = vec
                resp = self.client.table("scientific_questions").insert(payload).execute()
                row = (resp.data or [payload])[0]
                if row.get("id"):
                    self._record_question_event(
                        question_id=row["id"],
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="created",
                        summary=mut.summary,
                        new_text=mut.question_text,
                    )
                updated_questions.append(row)
                continue

            if action == "branch":
                parent = (
                    self._get_question(area_id, mut.question_id)
                    if mut.question_id
                    else None
                )
                payload = {
                    "area_id": area_id,
                    "question_text": mut.question_text,
                    "rationale": mut.rationale,
                    "status": "open",
                    "momentum_score": 1.0,
                }
                vec = self._safe_embed(mut.question_text, embed_fn)
                if vec is not None:
                    payload["embedding"] = vec
                resp = self.client.table("scientific_questions").insert(payload).execute()
                row = (resp.data or [payload])[0]
                if row.get("id"):
                    self._record_question_event(
                        question_id=row["id"],
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="branched",
                        summary=mut.summary,
                        previous_text=parent.get("question_text") if parent else None,
                        new_text=mut.question_text,
                    )
                updated_questions.append(row)
                continue

            existing = (
                self._get_question(area_id, mut.question_id)
                if mut.question_id
                else None
            )
            if existing is None:
                # Gracefully create if model referenced an unknown question_id
                payload = {
                    "area_id": area_id,
                    "question_text": mut.question_text,
                    "rationale": mut.rationale,
                    "status": "partially_addressed"
                    if action == "partially_address"
                    else ("resolved" if action == "resolve" else "open"),
                    "momentum_score": 1.0,
                }
                vec = self._safe_embed(mut.question_text, embed_fn)
                if vec is not None:
                    payload["embedding"] = vec
                resp = self.client.table("scientific_questions").insert(payload).execute()
                row = (resp.data or [payload])[0]
                if row.get("id"):
                    self._record_question_event(
                        question_id=row["id"],
                        area_id=area_id,
                        work_id=effective_work_id,
                        event_type="created",
                        summary=mut.summary,
                        new_text=mut.question_text,
                    )
                updated_questions.append(row)
                continue

            prev_text = existing.get("question_text")
            current_momentum = float(existing.get("momentum_score") or 0.0)
            updates: dict[str, Any] = {}
            event_type = "evidence_added"

            if action == "refine":
                updates = {
                    "question_text": mut.question_text,
                    "rationale": mut.rationale or existing.get("rationale"),
                    "momentum_score": current_momentum + 1.0,
                }
                vec = self._safe_embed(mut.question_text, embed_fn)
                if vec is not None:
                    updates["embedding"] = vec
                event_type = "refined"
            elif action == "add_evidence":
                updates = {
                    "momentum_score": current_momentum + 1.0,
                }
                if existing.get("status") == "open":
                    updates["status"] = "active"
                event_type = "evidence_added"
            elif action == "partially_address":
                updates = {
                    "status": "partially_addressed",
                    "momentum_score": current_momentum + 1.0,
                }
                event_type = "partially_addressed"
            elif action == "resolve":
                updates = {
                    "status": "resolved",
                    "momentum_score": current_momentum + 0.5,
                }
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
