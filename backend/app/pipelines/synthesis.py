"""Per-area synthesis pipeline generating insights and living frontier updates."""

from __future__ import annotations

import logging
from typing import Any

from app.config import Settings
from app.db import SkimRepository
from app.gemini_client import GeminiClient
from app.models import AreaSynthesisAnswerOutput

logger = logging.getLogger(__name__)

_VALID_SYNTHESIS_TARGETS = {"all", "insights", "frontier"}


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
    target: str = "all",
    model_override: str | None = None,
) -> dict[str, Any]:
    """Generate and persist area-wide synthesis insights and/or frontier question mutations."""
    if target not in _VALID_SYNTHESIS_TARGETS:
        raise ValueError(
            f"Invalid synthesis target {target!r}; expected one of "
            f"{sorted(_VALID_SYNTHESIS_TARGETS)}"
        )

    area_id = str(area["id"])
    area_name = str(area.get("name") or "")
    area_description = str(area.get("description") or "")

    included_items = repo.list_area_included_with_details(area_id)
    if not included_items:
        return {
            "area_id": area_id,
            "area_name": area_name,
            "status": "skipped",
            "reason": "no_included_papers",
            "target": target,
            "answers_saved": 0,
            "question_mutations_applied": 0,
            "seed_count": 0,
            "priority2_count": 0,
        }

    synthesis_questions: list[dict[str, Any]] = []
    if target in ("all", "insights"):
        synthesis_questions = repo.list_area_synthesis_questions(area_id, active_only=True)
        if target == "insights" and not synthesis_questions:
            return {
                "area_id": area_id,
                "area_name": area_name,
                "status": "skipped",
                "reason": "no_synthesis_questions",
                "target": target,
                "answers_saved": 0,
                "question_mutations_applied": 0,
                "seed_count": 0,
                "priority2_count": 0,
            }

    llm_settings = _load_user_llm_settings(repo, area)
    llm_models = llm_settings["models"]
    llm_prompts = llm_settings["prompts"]
    effective_override = (
        model_override.strip()
        if isinstance(model_override, str) and model_override.strip()
        else None
    )
    insights_model = (
        effective_override
        or llm_models.get("synthesis")
        or getattr(settings, "gemini_synthesis_model", None)
        or settings.gemini_analysis_model
    )
    frontier_model = (
        effective_override
        or llm_models.get("frontier")
        or llm_models.get("synthesis")
        or getattr(settings, "gemini_frontier_model", None)
        or getattr(settings, "gemini_synthesis_model", None)
        or settings.gemini_analysis_model
    )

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
    valid_work_ids = {
        str(item["work_id"]) for item in (seed_items + p2_items) if item.get("work_id") is not None
    }

    active_frontier_questions = repo.list_area_questions(area_id)

    answers_saved = 0
    if target in ("all", "insights") and synthesis_questions:
        synth_kwargs: dict[str, Any] = {"model": insights_model}
        if llm_prompts:
            synth_kwargs["prompts"] = llm_prompts
        batch = gemini.synthesize_area(
            area_name=area_name,
            area_description=area_description,
            seed_papers=seed_payload,
            priority2_papers=p2_payload,
            synthesis_questions=synthesis_questions,
            active_frontier_questions=active_frontier_questions,
            **synth_kwargs,
        )
        valid_question_ids = {str(q["id"]) for q in synthesis_questions if q.get("id") is not None}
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
                model_used=insights_model,
            )
            if filtered_answers
            else []
        )
        answers_saved = len(saved)

    question_mutations_applied = 0
    if target in ("all", "frontier"):
        frontier_kwargs: dict[str, Any] = {"model": frontier_model}
        if llm_prompts:
            frontier_kwargs["prompts"] = llm_prompts
        frontier_out = gemini.synthesize_frontier_questions(
            area_name=area_name,
            area_description=area_description,
            seed_papers=seed_payload,
            priority2_papers=p2_payload,
            active_frontier_questions=active_frontier_questions,
            **frontier_kwargs,
        )
        raw_muts = getattr(frontier_out, "question_mutations", None)
        apply_mutations = getattr(repo, "apply_question_mutations", None)
        if isinstance(raw_muts, list) and raw_muts and callable(apply_mutations):
            applied = apply_mutations(
                area_id,
                work_id=None,
                mutations=raw_muts,
                embed_fn=getattr(gemini, "embed_text", None),
                valid_work_ids=valid_work_ids,
            )
            question_mutations_applied = len(applied) if isinstance(applied, list) else 0

    return {
        "area_id": area_id,
        "area_name": area_name,
        "status": "completed",
        "target": target,
        "answers_saved": answers_saved,
        "question_mutations_applied": question_mutations_applied,
        "seed_count": len(seed_items),
        "priority2_count": len(p2_items),
        "model_used": insights_model,
        "frontier_model_used": frontier_model,
    }


def run_area_synthesis(
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    area_id: str | None = None,
    target: str = "all",
    model_override: str | None = None,
) -> list[dict[str, Any]]:
    """Run area-wide synthesis for each active scientific area with error isolation."""
    if target not in _VALID_SYNTHESIS_TARGETS:
        raise ValueError(
            f"Invalid synthesis target {target!r}; expected one of "
            f"{sorted(_VALID_SYNTHESIS_TARGETS)}"
        )
    areas = repo.list_active_areas(area_id=area_id)
    results: list[dict[str, Any]] = []
    for area in areas:
        try:
            results.append(
                synthesize_area_overview(
                    area,
                    repo,
                    gemini,
                    settings,
                    target=target,
                    model_override=model_override,
                )
            )
        except Exception as exc:
            logger.exception("Area synthesis failed for area %s", area.get("id"))
            results.append(
                {
                    "area_id": str(area.get("id") or ""),
                    "area_name": str(area.get("name") or ""),
                    "status": "failed",
                    "target": target,
                    "error": str(exc),
                }
            )
    return results
