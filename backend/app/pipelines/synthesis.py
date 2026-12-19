"""Per-area synthesis pipeline generating answers grounded primarily in P1 Seed papers."""

from __future__ import annotations

import logging
from typing import Any

from app.config import Settings
from app.db import SkimRepository
from app.gemini_client import GeminiClient
from app.models import AreaSynthesisAnswerOutput

logger = logging.getLogger(__name__)


def _sort_key_newest_first(item: dict[str, Any]) -> str:
    work = item.get("work") if isinstance(item.get("work"), dict) else {}
    published = str(work.get("published_at") or "").strip()
    discovered = str(item.get("discovered_at") or "").strip()
    return published or discovered


def _enrich_item_answers(
    item: dict[str, Any],
    question_labels: dict[str, str],
) -> dict[str, Any]:
    raw_answers = item.get("answers") or []
    enriched_answers = [
        {
            **ans,
            "label": (
                ans.get("label")
                or question_labels.get(str(ans.get("question_id") or ""))
                or ans.get("question_id")
            ),
        }
        for ans in raw_answers
        if isinstance(ans, dict)
    ]
    return {**item, "answers": enriched_answers}


def _filter_synthesis_answers(
    answers: list[AreaSynthesisAnswerOutput],
    valid_question_ids: set[str],
    valid_work_ids: set[str],
) -> list[AreaSynthesisAnswerOutput]:
    """Keep valid synthesis answers and strictly filter cited_work_ids to retrieved works."""
    deduped: dict[str, AreaSynthesisAnswerOutput] = {}
    for ans in answers:
        qid = str(ans.question_id).strip()
        if qid not in valid_question_ids:
            continue
        body = str(ans.answer_markdown).strip()
        if not body:
            continue
        filtered_citations = list(
            dict.fromkeys(str(wid) for wid in ans.cited_work_ids if str(wid) in valid_work_ids)
        )
        deduped[qid] = AreaSynthesisAnswerOutput(
            question_id=qid,
            answer_markdown=body,
            cited_work_ids=filtered_citations,
        )
    return list(deduped.values())


def synthesize_area_overview(
    area: dict[str, Any],
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    max_seed_papers: int = 100,
    max_p2_papers: int = 30,
) -> dict[str, Any]:
    """Generate and persist area-wide synthesis answers prioritizing P1 Seed papers."""
    area_id = str(area["id"])
    area_name = str(area.get("name") or "")
    area_description = str(area.get("description") or "")

    synthesis_questions = repo.list_area_synthesis_questions(area_id, active_only=True)
    if not synthesis_questions:
        return {
            "area_id": area_id,
            "area_name": area_name,
            "status": "skipped",
            "reason": "no_synthesis_questions",
            "answers_saved": 0,
            "seed_count": 0,
            "priority2_count": 0,
        }

    included_items = repo.list_area_included_with_details(area_id)
    if not included_items:
        return {
            "area_id": area_id,
            "area_name": area_name,
            "status": "skipped",
            "reason": "no_included_papers",
            "answers_saved": 0,
            "seed_count": 0,
            "priority2_count": 0,
        }

    seed_items: list[dict[str, Any]] = []
    p2_items: list[dict[str, Any]] = []
    for item in included_items:
        if item.get("priority") == 1 or bool(item.get("is_seed")):
            seed_items.append(item)
        else:
            p2_items.append(item)

    seed_items.sort(key=_sort_key_newest_first, reverse=True)
    p2_items.sort(key=_sort_key_newest_first, reverse=True)
    seed_items = seed_items[: max(0, max_seed_papers)]
    p2_items = p2_items[: max(0, max_p2_papers)]

    extraction_questions = repo.list_area_extraction_questions(area_id, active_only=False)
    question_labels = {
        str(q["id"]): str(q.get("label") or q.get("key") or q["id"])
        for q in extraction_questions
        if q.get("id") is not None
    }
    seed_payload = [_enrich_item_answers(item, question_labels) for item in seed_items]
    p2_payload = [_enrich_item_answers(item, question_labels) for item in p2_items]

    active_frontier_questions = repo.list_area_questions(area_id)

    batch = gemini.synthesize_area(
        area_name=area_name,
        area_description=area_description,
        seed_papers=seed_payload,
        priority2_papers=p2_payload,
        synthesis_questions=synthesis_questions,
        active_frontier_questions=active_frontier_questions,
    )

    valid_question_ids = {str(q["id"]) for q in synthesis_questions if q.get("id") is not None}
    valid_work_ids = {
        str(item["work_id"]) for item in (seed_items + p2_items) if item.get("work_id") is not None
    }
    filtered_answers = _filter_synthesis_answers(
        batch.answers,
        valid_question_ids=valid_question_ids,
        valid_work_ids=valid_work_ids,
    )
    saved = (
        repo.save_area_synthesis_answers(
            area_id=area_id,
            answers=filtered_answers,
            seed_count=len(seed_items),
            priority2_count=len(p2_items),
            model_used=settings.gemini_analysis_model,
        )
        if filtered_answers
        else []
    )
    return {
        "area_id": area_id,
        "area_name": area_name,
        "status": "completed",
        "answers_saved": len(saved),
        "seed_count": len(seed_items),
        "priority2_count": len(p2_items),
        "model_used": settings.gemini_analysis_model,
    }


def run_area_synthesis(
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    area_id: str | None = None,
) -> list[dict[str, Any]]:
    """Run area-wide synthesis for each active scientific area with error isolation."""
    areas = repo.list_active_areas(area_id=area_id)
    results: list[dict[str, Any]] = []
    for area in areas:
        try:
            results.append(synthesize_area_overview(area, repo, gemini, settings))
        except Exception as exc:
            logger.exception("Area synthesis failed for area %s", area.get("id"))
            results.append(
                {
                    "area_id": str(area.get("id") or ""),
                    "area_name": str(area.get("name") or ""),
                    "status": "failed",
                    "error": str(exc),
                }
            )
    return results
