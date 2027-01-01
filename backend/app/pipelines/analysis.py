"""Per-area deep analysis pipeline for included papers."""

from __future__ import annotations

import json
import logging
from typing import Any

from app.config import Settings
from app.db import SkimRepository
from app.fulltext.cascade import FullTextCascade
from app.fulltext.verifier import verify_fulltext_metadata_match
from app.gemini_client import GeminiClient
from app.models import PaperQuestionAnswerOutput, PaperRelationOutput

logger = logging.getLogger(__name__)


def _parse_embedding(value: Any) -> list[float] | None:
    """Parse a pgvector embedding returned as a list or JSON string."""
    if value is None:
        return None
    if isinstance(value, (list, tuple)):
        try:
            return [float(x) for x in value]
        except (TypeError, ValueError):
            return None
    if isinstance(value, str):
        raw = value.strip()
        if not raw:
            return None
        try:
            parsed = json.loads(raw)
        except ValueError:
            return None
        if isinstance(parsed, list):
            try:
                return [float(x) for x in parsed]
            except (TypeError, ValueError):
                return None
    return None


def _embedding_text_for_work(work: dict[str, Any]) -> str:
    title = str(work.get("title") or "").strip()
    abstract = str(work.get("abstract") or "").strip()
    parts = [part for part in (title, abstract) if part]
    return "\n\n".join(parts)


def _filter_relations(
    source_work_id: str,
    prior_papers: list[dict[str, Any]],
    relations: list[PaperRelationOutput],
) -> list[PaperRelationOutput]:
    """Keep only valid, non-self, deduplicated relations targeting retrieved prior works."""
    valid_targets: set[str] = set()
    for paper in prior_papers:
        target_id = paper.get("work_id") or paper.get("id")
        if target_id:
            valid_targets.add(str(target_id))
    valid_targets.discard(source_work_id)

    filtered: list[PaperRelationOutput] = []
    seen: set[tuple[str, str]] = set()
    for rel in relations:
        target_id = str(rel.target_work_id)
        if target_id == source_work_id or target_id not in valid_targets:
            continue
        key = (target_id, rel.relation_type)
        if key in seen:
            continue
        seen.add(key)
        filtered.append(rel)
    return filtered


def _filter_question_answers(
    answers: list[PaperQuestionAnswerOutput],
    valid_question_ids: set[str],
) -> list[PaperQuestionAnswerOutput]:
    """Keep only deduplicated, non-empty answers targeting valid extraction question IDs."""
    if not answers or not valid_question_ids:
        return []
    deduped: dict[str, PaperQuestionAnswerOutput] = {}
    for ans in answers:
        qid = str(ans.question_id).strip()
        if qid not in valid_question_ids:
            continue
        if not str(ans.answer_text).strip():
            continue
        deduped[qid] = ans.model_copy(update={"question_id": qid})
    return list(deduped.values())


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


def analyze_included_work(
    area: dict[str, Any],
    work: dict[str, Any],
    repo: SkimRepository,
    gemini: GeminiClient,
    cascade: FullTextCascade,
    settings: Settings,
    model_override: str | None = None,
) -> dict[str, Any]:
    """Run full-text acquisition and deep Gemini analysis for one included paper in an area."""
    area_id = str(area["id"])
    work_id = str(work["id"])
    llm_settings = _load_user_llm_settings(repo, area)
    llm_models = llm_settings["models"]
    llm_prompts = llm_settings["prompts"]
    cleaned_override = (
        model_override.strip()
        if isinstance(model_override, str) and model_override.strip()
        else None
    )
    analysis_model_override = cleaned_override or llm_models.get("analysis")
    effective_model = analysis_model_override or settings.gemini_analysis_model

    repo.upsert_paper_analysis(
        area_id,
        work_id,
        {
            "status": "processing",
            "error_message": None,
            "model_used": effective_model,
        },
    )

    try:
        fulltext = cascade.fetch(work, repo)
        has_fulltext_payload = bool(fulltext.text) or bool(fulltext.pdf_bytes)
        if fulltext.source != "none" and has_fulltext_payload:
            recorder = getattr(repo, "record_work_fulltext_match", None)
            if callable(recorder):
                try:
                    match = verify_fulltext_metadata_match(
                        work,
                        text=fulltext.text,
                        pdf_bytes=fulltext.pdf_bytes,
                    )
                    recorder(work_id, match)
                except Exception:
                    logger.warning(
                        "Failed to record full-text metadata match for work %s",
                        work_id,
                        exc_info=True,
                    )

        embedding = _parse_embedding(work.get("embedding"))
        if embedding is None:
            embed_text = _embedding_text_for_work(work)
            if embed_text:
                embedding = gemini.embed_text(embed_text)

        if embedding is not None:
            raw_prior = repo.match_area_included_works(
                area_id,
                embedding,
                exclude_work_id=work_id,
                match_count=8,
            )
            prior_papers = [
                paper
                for paper in raw_prior
                if str(paper.get("work_id") or paper.get("id") or "") != work_id
            ]
        else:
            prior_papers = []

        extraction_questions = repo.list_area_extraction_questions(area_id)

        analyze_kwargs: dict[str, Any] = {}
        if analysis_model_override:
            analyze_kwargs["model"] = analysis_model_override
        if llm_prompts:
            analyze_kwargs["prompts"] = llm_prompts

        analysis = gemini.analyze_paper(
            area_name=str(area.get("name") or ""),
            area_description=str(area.get("description") or ""),
            work=work,
            fulltext=fulltext,
            prior_papers=prior_papers,
            active_questions=[],
            extraction_questions=extraction_questions,
            **analyze_kwargs,
        )

        analysis_depth = (
            "full_text" if fulltext.source != "none" and has_fulltext_payload else "abstract_only"
        )

        saved_analysis = repo.upsert_paper_analysis(
            area_id,
            work_id,
            {
                "status": "completed",
                "analysis_depth": analysis_depth,
                "main_findings_summary": analysis.main_findings_summary,
                "findings_structured": analysis.findings_structured.model_dump(mode="json"),
                "frontier_movement_summary": analysis.frontier_movement_summary,
                "methods_tags": list(analysis.methods_tags),
                "datasets_tags": list(analysis.datasets_tags),
                "novelty_score": float(analysis.novelty_score),
                "model_used": effective_model,
                "error_message": None,
            },
        )

        valid_relations = _filter_relations(work_id, prior_papers, analysis.relations)
        saved_relations = (
            repo.save_paper_relations(area_id, work_id, valid_relations) if valid_relations else []
        )

        # Frontier question mutations are handled exclusively by synthesis (target="frontier").

        valid_extraction_ids = {
            str(q["id"]) for q in extraction_questions if q.get("id") is not None
        }
        valid_answers = _filter_question_answers(analysis.question_answers, valid_extraction_ids)
        saved_answers = (
            repo.upsert_paper_question_answers(area_id, work_id, valid_answers)
            if valid_answers
            else []
        )

        return {
            "area_id": area_id,
            "work_id": work_id,
            "status": "completed",
            "analysis_depth": analysis_depth,
            "fulltext_source": fulltext.source,
            "relations_saved": len(saved_relations),
            "question_mutations_applied": 0,
            "question_answers_saved": len(saved_answers),
            "analysis": saved_analysis,
        }
    except Exception as exc:
        logger.exception("Deep analysis failed for area=%s work=%s", area_id, work_id)
        try:
            repo.upsert_paper_analysis(
                area_id,
                work_id,
                {
                    "status": "failed",
                    "error_message": str(exc)[:2000],
                    "model_used": effective_model,
                },
            )
        except Exception:
            logger.exception(
                "Failed to persist failure status for area=%s work=%s",
                area_id,
                work_id,
            )
        return {
            "area_id": area_id,
            "work_id": work_id,
            "status": "failed",
            "error_message": str(exc),
        }


def run_pending_analyses(
    repo: SkimRepository,
    gemini: GeminiClient,
    cascade: FullTextCascade,
    settings: Settings,
    area_id: str | None = None,
    work_id: str | None = None,
    limit: int = 20,
    model_override: str | None = None,
) -> list[dict[str, Any]]:
    """Process included papers waiting for deep analysis (or force-analyze one work)."""
    pending = repo.list_included_pending_analysis(
        area_id=area_id,
        limit=limit,
        force_work_id=work_id,
    )
    results: list[dict[str, Any]] = []

    for item in pending:
        item_area_id = str(item.get("area_id") or "")
        item_work_id = str(item.get("work_id") or "")
        area = item.get("area") or (repo.get_area(item_area_id) if item_area_id else None)
        work = item.get("work") or (repo.get_work(item_work_id) if item_work_id else None)

        if not area or not work:
            logger.warning(
                "Skipping pending analysis with missing area/work: area=%s work=%s",
                item_area_id,
                item_work_id,
            )
            results.append(
                {
                    "area_id": item_area_id,
                    "work_id": item_work_id,
                    "status": "failed",
                    "error_message": "Missing area or work record",
                }
            )
            continue

        result = analyze_included_work(
            area,
            work,
            repo,
            gemini,
            cascade,
            settings,
            model_override=model_override,
        )
        results.append(result)

    return results


def backfill_missing_extraction_answers(
    repo: SkimRepository,
    gemini: GeminiClient,
    cascade: FullTextCascade,
    settings: Settings,
    area_id: str | None = None,
    limit: int = 20,
    model_override: str | None = None,
) -> list[dict[str, Any]]:
    """Populate newly added area extraction questions without re-running full paper analysis."""
    del settings  # reserved for future concurrency/model overrides
    cleaned_override = (
        model_override.strip()
        if isinstance(model_override, str) and model_override.strip()
        else None
    )
    remaining = max(0, int(limit))
    if remaining == 0:
        return []

    areas = repo.list_active_areas(area_id=area_id)
    results: list[dict[str, Any]] = []

    for area in areas:
        if remaining <= 0:
            break
        aid = str(area.get("id") or "")
        if not aid:
            continue
        missing_items = repo.list_papers_missing_extraction_answers(aid, limit=remaining)
        for item in missing_items:
            item_area_id = str(item.get("area_id") or aid)
            item_work_id = str(item.get("work_id") or "")
            item_area = item.get("area") or area
            item_work = item.get("work") or (repo.get_work(item_work_id) if item_work_id else None)
            missing_questions = list(item.get("missing_questions") or [])

            if not item_work or not missing_questions:
                results.append(
                    {
                        "area_id": item_area_id,
                        "work_id": item_work_id,
                        "status": "failed",
                        "error_message": "Missing work or extraction questions",
                    }
                )
                remaining -= 1
                continue

            try:
                llm_settings = _load_user_llm_settings(repo, item_area)
                llm_models = llm_settings["models"]
                llm_prompts = llm_settings["prompts"]
                backfill_kwargs: dict[str, Any] = {}
                effective_backfill_model = cleaned_override or llm_models.get("analysis")
                if effective_backfill_model:
                    backfill_kwargs["model"] = effective_backfill_model
                if llm_prompts:
                    backfill_kwargs["prompts"] = llm_prompts
                fulltext = cascade.fetch(item_work, repo)
                output = gemini.backfill_extraction_answers(
                    area_name=str(item_area.get("name") or ""),
                    area_description=str(item_area.get("description") or ""),
                    work=item_work,
                    fulltext=fulltext,
                    missing_questions=missing_questions,
                    analysis_summary=item.get("analysis_summary"),
                    **backfill_kwargs,
                )
                valid_ids = {str(q["id"]) for q in missing_questions if q.get("id") is not None}
                valid_answers = _filter_question_answers(output.question_answers, valid_ids)
                saved = (
                    repo.upsert_paper_question_answers(item_area_id, item_work_id, valid_answers)
                    if valid_answers
                    else []
                )
                results.append(
                    {
                        "area_id": item_area_id,
                        "work_id": item_work_id,
                        "status": "completed",
                        "answers_saved": len(saved),
                        "missing_count": len(missing_questions),
                    }
                )
            except Exception as exc:
                logger.exception(
                    "Extraction backfill failed for area=%s work=%s",
                    item_area_id,
                    item_work_id,
                )
                results.append(
                    {
                        "area_id": item_area_id,
                        "work_id": item_work_id,
                        "status": "failed",
                        "error_message": str(exc),
                    }
                )
            remaining -= 1

    return results


def sync_missing_fulltexts(
    repo: SkimRepository,
    cascade: FullTextCascade,
    area_id: str | None = None,
    work_id: str | None = None,
    limit: int = 50,
    queue_reanalysis: bool = True,
) -> list[dict[str, Any]]:
    """Fetch missing full texts for included works and optionally queue re-analysis."""
    items = repo.list_included_missing_fulltext(
        area_id=area_id,
        work_id=work_id,
        limit=limit,
    )
    results: list[dict[str, Any]] = []

    for item in items:
        wid = str(item.get("work_id") or "")
        area_ids = [str(aid) for aid in (item.get("area_ids") or []) if aid]
        work = item.get("work") or (repo.get_work(wid) if wid else None)
        if not work:
            results.append(
                {
                    "work_id": wid,
                    "area_ids": area_ids,
                    "status": "skipped",
                    "fulltext_source": "none",
                    "storage_path": None,
                    "reanalysis_queued": False,
                    "error_message": "Missing work record",
                }
            )
            continue

        try:
            fulltext = cascade.fetch(work, repo)
        except Exception as exc:
            logger.exception("Full-text fetch failed for work=%s", wid)
            results.append(
                {
                    "work_id": wid,
                    "doi": work.get("doi"),
                    "area_ids": area_ids,
                    "status": "skipped",
                    "fulltext_source": "none",
                    "storage_path": None,
                    "reanalysis_queued": False,
                    "error_message": str(exc),
                }
            )
            continue

        fetched = fulltext.source != "none" and bool(fulltext.text or fulltext.pdf_bytes)
        queued_areas: list[str] = []
        if fetched and queue_reanalysis:
            for aid in area_ids:
                repo.upsert_paper_analysis(
                    aid,
                    wid,
                    {"status": "queued", "error_message": None},
                )
                queued_areas.append(aid)

        results.append(
            {
                "work_id": wid,
                "doi": work.get("doi"),
                "area_ids": area_ids,
                "status": "fetched" if fetched else "skipped",
                "fulltext_source": fulltext.source,
                "storage_path": fulltext.storage_path,
                "reanalysis_queued": bool(queued_areas),
                "queued_area_ids": queued_areas,
            }
        )

    return results
