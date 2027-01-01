"""Per-area v2 synthesis pipeline: Area Decomposition & Frontier Lineage DAG."""

from __future__ import annotations

import logging
import math
import re
from typing import Any

from app.config import Settings
from app.db import SkimRepository, parse_vector
from app.gemini_client import GeminiClient
from app.models import AreaSynthesisAnswerOutput, snap_half_step

logger = logging.getLogger(__name__)

_VALID_SYNTHESIS_TARGETS = {"all", "insights", "frontier"}
_ACTIVE_QUESTION_STATUSES = frozenset({"open", "active", "partially_addressed"})
_HIGH_SIGNAL_RELATIONS = frozenset({"borrows_method", "contradicts"})
_INLINE_UUID_RE = re.compile(
    r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
)


def _load_user_llm_settings(repo: Any, area: dict[str, Any]) -> dict[str, dict[str, str]]:
    user_id = area.get("user_id")
    getter = getattr(repo, "get_user_llm_settings", None)
    if not user_id or not callable(getter):
        return {"models": {}, "prompts": {}, "thinking_levels": {}}
    raw = getter(str(user_id))
    if not isinstance(raw, dict):
        return {"models": {}, "prompts": {}, "thinking_levels": {}}
    models = raw.get("models") if isinstance(raw.get("models"), dict) else {}
    prompts = raw.get("prompts") if isinstance(raw.get("prompts"), dict) else {}
    thinking = (
        raw.get("thinking_levels") if isinstance(raw.get("thinking_levels"), dict) else {}
    )
    return {"models": models, "prompts": prompts, "thinking_levels": thinking}


def _sort_key_newest_first(item: dict[str, Any]) -> str:
    work = item.get("work") if isinstance(item.get("work"), dict) else {}
    published = str(work.get("published_at") or "").strip()
    discovered = str(item.get("discovered_at") or "").strip()
    return published or discovered


def _item_tags(item: dict[str, Any]) -> set[str]:
    analysis = item.get("analysis") if isinstance(item.get("analysis"), dict) else {}
    tags: set[str] = set()
    for field in ("methods_tags", "datasets_tags"):
        raw = analysis.get(field) or []
        for t in raw:
            norm = str(t).strip().lower()
            if norm:
                tags.add(norm)
    return tags


def _item_novelty(item: dict[str, Any]) -> float:
    analysis = item.get("analysis") if isinstance(item.get("analysis"), dict) else {}
    try:
        return float(analysis.get("novelty_score") or 0.0)
    except (TypeError, ValueError):
        return 0.0


def select_diverse_t2_papers(
    p2_items: list[dict[str, Any]],
    t1_items: list[dict[str, Any]],
    paper_relations: list[dict[str, Any]] | None = None,
    *,
    max_p2_papers: int = 40,
) -> list[dict[str, Any]]:
    """Select up to max_p2_papers diverse T2 bridging works using 3 buckets.

    Bucket 1 (~40%): newest T2 papers by published_at.
    Bucket 2 (~35%): highest-novelty or borrows_method / contradicts T2 papers.
    Bucket 3 (~25%): greedy set-cover over methods_tags / datasets_tags not covered by T1.
    """
    cap = max(0, max_p2_papers)
    if cap == 0 or not p2_items:
        return []
    ordered_recent = sorted(p2_items, key=_sort_key_newest_first, reverse=True)
    if len(ordered_recent) <= cap:
        return ordered_recent

    selected: list[dict[str, Any]] = []
    selected_ids: set[str] = set()

    def _add(item: dict[str, Any]) -> bool:
        wid = str(item.get("work_id") or "")
        if wid in selected_ids:
            return False
        selected.append(item)
        if wid:
            selected_ids.add(wid)
        return True

    # Bucket 1: ~40% newest
    n_recent = max(1, round(cap * 0.40))
    for item in ordered_recent:
        if len(selected) >= min(n_recent, cap):
            break
        _add(item)

    if len(selected) >= cap:
        return selected

    # Bucket 2: ~35% highest-novelty / borrows_method / contradicts
    high_signal_wids: set[str] = set()
    for rel in paper_relations or []:
        if str(rel.get("relation_type") or "") in _HIGH_SIGNAL_RELATIONS:
            src = str(rel.get("source_work_id") or "")
            tgt = str(rel.get("target_work_id") or "")
            if src:
                high_signal_wids.add(src)
            if tgt:
                high_signal_wids.add(tgt)

    n_signal = round(cap * 0.35)
    signal_target = min(cap, len(selected) + n_signal)
    remaining_for_signal = [
        item for item in ordered_recent if str(item.get("work_id") or "") not in selected_ids
    ]
    remaining_for_signal.sort(
        key=lambda item: (
            1 if str(item.get("work_id") or "") in high_signal_wids else 0,
            _item_novelty(item),
            _sort_key_newest_first(item),
        ),
        reverse=True,
    )
    for item in remaining_for_signal:
        if len(selected) >= signal_target:
            break
        _add(item)

    if len(selected) >= cap:
        return selected

    # Bucket 3: ~25% greedy set-cover over methods_tags / datasets_tags uncovered by T1
    covered_tags: set[str] = set()
    for t1 in t1_items:
        covered_tags.update(_item_tags(t1))
    for item in selected:
        covered_tags.update(_item_tags(item))

    pool = [
        item for item in ordered_recent if str(item.get("work_id") or "") not in selected_ids
    ]
    while len(selected) < cap and pool:
        best_idx = -1
        best_gain = 0
        best_tie = (-1.0, "")
        for idx, item in enumerate(pool):
            gain = len(_item_tags(item) - covered_tags)
            tie = (_item_novelty(item), _sort_key_newest_first(item))
            if gain > best_gain or (gain == best_gain and gain > 0 and tie > best_tie):
                best_idx = idx
                best_gain = gain
                best_tie = tie
        if best_idx < 0:
            break
        chosen = pool.pop(best_idx)
        _add(chosen)
        covered_tags.update(_item_tags(chosen))

    # Fill any remaining slots with highest-novelty / newest leftovers.
    if len(selected) < cap and pool:
        pool.sort(
            key=lambda item: (_sort_key_newest_first(item), _item_novelty(item)),
            reverse=True,
        )
        for item in pool:
            if len(selected) >= cap:
                break
            _add(item)

    return selected


def _cosine_similarity(vec_a: list[float], vec_b: list[float]) -> float:
    if not vec_a or not vec_b or len(vec_a) != len(vec_b):
        return 0.0
    dot = sum(a * b for a, b in zip(vec_a, vec_b, strict=True))
    norm_a = math.sqrt(sum(a * a for a in vec_a))
    norm_b = math.sqrt(sum(b * b for b in vec_b))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return dot / (norm_a * norm_b)


def compute_duplicate_question_pairs(
    questions: list[dict[str, Any]],
    *,
    threshold: float = 0.80,
) -> list[dict[str, Any]]:
    """Return active question pairs whose embedding cosine similarity >= threshold."""
    embedded: list[tuple[dict[str, Any], list[float]]] = []
    for q in questions:
        vec = parse_vector(q.get("embedding"))
        if vec is not None and q.get("id"):
            embedded.append((q, vec))
    pairs: list[dict[str, Any]] = []
    for i in range(len(embedded)):
        q_a, vec_a = embedded[i]
        for j in range(i + 1, len(embedded)):
            q_b, vec_b = embedded[j]
            sim = _cosine_similarity(vec_a, vec_b)
            if sim >= threshold:
                pairs.append(
                    {
                        "question_id_a": str(q_a["id"]),
                        "question_text_a": str(q_a.get("question_text") or ""),
                        "question_id_b": str(q_b["id"]),
                        "question_text_b": str(q_b.get("question_text") or ""),
                        "cosine_similarity": round(sim, 4),
                    }
                )
    pairs.sort(key=lambda p: p["cosine_similarity"], reverse=True)
    return pairs


def compute_pareto_hull_summary(questions: list[dict[str, Any]]) -> dict[str, Any]:
    """Compute non-dominated Pareto hull and sparse region hints over active questions."""
    scored: list[dict[str, Any]] = []
    unscored_count = 0
    for q in questions:
        imp = q.get("impact_score")
        fea = q.get("feasibility_score")
        if (
            not isinstance(imp, bool)
            and not isinstance(fea, bool)
            and isinstance(imp, int | float)
            and isinstance(fea, int | float)
        ):
            snapped_imp = snap_half_step(imp)
            snapped_fea = snap_half_step(fea)
            if snapped_imp is None or snapped_fea is None:
                unscored_count += 1
                continue
            scored.append(
                {
                    "id": str(q.get("id") or ""),
                    "short_title": q.get("short_title"),
                    "question_text": str(q.get("question_text") or ""),
                    "impact_score": snapped_imp,
                    "feasibility_score": snapped_fea,
                    "tier_profile": q.get("tier_profile"),
                    "archetype": q.get("archetype"),
                }
            )
        else:
            unscored_count += 1

    non_dominated: list[dict[str, Any]] = []
    for item in scored:
        imp, fea = item["impact_score"], item["feasibility_score"]
        dominated = any(
            other is not item
            and other["impact_score"] >= imp
            and other["feasibility_score"] >= fea
            and (other["impact_score"] > imp or other["feasibility_score"] > fea)
            for other in scored
        )
        if not dominated:
            non_dominated.append(item)
    non_dominated.sort(key=lambda x: (x["feasibility_score"], -x["impact_score"]))

    weak_non_dominated: list[dict[str, Any]] = []
    for item in scored:
        imp, fea = item["impact_score"], item["feasibility_score"]
        strictly_dominated = any(
            other is not item
            and other["impact_score"] > imp
            and other["feasibility_score"] > fea
            for other in scored
        )
        if not strictly_dominated:
            weak_non_dominated.append(item)
    weak_non_dominated.sort(key=lambda x: (x["feasibility_score"], -x["impact_score"]))

    quadrants = {
        "strategic_pareto_4_5": sum(
            1 for q in scored if q["impact_score"] >= 4.0 and q["feasibility_score"] >= 4.0
        ),
        "moonshots_high_impact_low_feas": sum(
            1 for q in scored if q["impact_score"] >= 4.0 and q["feasibility_score"] <= 2.0
        ),
        "quick_wins_low_impact_high_feas": sum(
            1 for q in scored if q["impact_score"] <= 2.0 and q["feasibility_score"] >= 4.0
        ),
        "mid_bridge_zone": sum(
            1 for q in scored if q["impact_score"] >= 3.0 and 2.5 <= q["feasibility_score"] <= 3.5
        ),
    }
    sparse_regions = [name for name, count in quadrants.items() if count == 0]
    return {
        "active_count": len(questions),
        "scored_count": len(scored),
        "unscored_count": unscored_count,
        "non_dominated_frontier": non_dominated,
        "weak_pareto_frontier": weak_non_dominated,
        "quadrant_counts": quadrants,
        "sparse_regions": sparse_regions,
    }


def _format_decomposition_markdown(
    answers: list[dict[str, Any]],
    question_texts: dict[str, str],
) -> str:
    sections: list[str] = []
    for ans in answers:
        qid = str(ans.get("question_id") or "")
        body = str(ans.get("answer_markdown") or "").strip()
        if not body:
            continue
        heading = question_texts.get(qid) or qid or "Section"
        sections.append(f"### {heading}\n{body}")
    return "\n\n".join(sections)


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
    synthesis_questions: list[dict[str, Any]] | None = None,
) -> list[AreaSynthesisAnswerOutput]:
    """Keep valid synthesis answers, normalize IDs/aliases, and strictly filter citations."""
    qid_lookup: dict[str, str] = {
        str(vid).strip().lower(): str(vid) for vid in valid_question_ids if str(vid).strip()
    }
    if synthesis_questions:
        for idx, q in enumerate(synthesis_questions, start=1):
            canonical = str(q.get("id") or "").strip()
            if not canonical or canonical not in valid_question_ids:
                continue
            qid_lookup.setdefault(canonical.lower(), canonical)
            key_val = str(q.get("key") or "").strip().lower()
            if key_val:
                qid_lookup.setdefault(key_val, canonical)
            text_val = str(q.get("question_text") or "").strip().lower()
            if text_val:
                qid_lookup.setdefault(text_val, canonical)
            for alias in (f"{idx}", f"§{idx}", f"sq-{idx}", f"section {idx}"):
                qid_lookup.setdefault(alias, canonical)

    work_id_lookup: dict[str, str] = {
        str(wid).strip().lower(): str(wid) for wid in valid_work_ids if str(wid).strip()
    }

    deduped: dict[str, AreaSynthesisAnswerOutput] = {}
    for ans in answers:
        cleaned_qid = str(ans.question_id).strip().strip("[]<>\"'").strip().lower()
        resolved_qid = qid_lookup.get(cleaned_qid)
        if resolved_qid is None:
            logger.warning(
                "Dropping synthesis answer with unrecognized question_id=%r (expected one of %s)",
                ans.question_id,
                sorted(valid_question_ids),
            )
            continue
        body = str(ans.answer_markdown).strip()
        if not body:
            continue

        filtered_citations: list[str] = []
        seen_citations: set[str] = set()
        for raw_wid in ans.cited_work_ids:
            cleaned_wid = str(raw_wid).strip().strip("[]<>\"'").strip().lower()
            canonical_wid = work_id_lookup.get(cleaned_wid)
            if canonical_wid and canonical_wid not in seen_citations:
                seen_citations.add(canonical_wid)
                filtered_citations.append(canonical_wid)
        for inline_uuid in _INLINE_UUID_RE.findall(body):
            canonical_wid = work_id_lookup.get(inline_uuid.lower())
            if canonical_wid and canonical_wid not in seen_citations:
                seen_citations.add(canonical_wid)
                filtered_citations.append(canonical_wid)

        deduped[resolved_qid] = AreaSynthesisAnswerOutput(
            question_id=resolved_qid,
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
    max_p2_papers: int = 40,
    target: str = "all",
    model_override: str | None = None,
    thinking_level_override: str | None = None,
) -> dict[str, Any]:
    """Generate and persist Stage 1 decomposition and/or Stage 2 frontier DAG mutations."""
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
    llm_thinking = llm_settings["thinking_levels"]

    effective_override = (
        model_override.strip()
        if isinstance(model_override, str) and model_override.strip()
        else None
    )
    effective_thinking_override = (
        thinking_level_override.strip().lower()
        if isinstance(thinking_level_override, str) and thinking_level_override.strip()
        else None
    )
    default_thinking = getattr(settings, "gemini_synthesis_thinking_level", "xhigh")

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
    insights_thinking = (
        effective_thinking_override
        or llm_thinking.get("synthesis")
        or default_thinking
    )
    frontier_thinking = (
        effective_thinking_override
        or llm_thinking.get("frontier")
        or llm_thinking.get("synthesis")
        or default_thinking
    )

    seed_items: list[dict[str, Any]] = []
    p2_items: list[dict[str, Any]] = []
    for item in included_items:
        if item.get("priority") == 1 or bool(item.get("is_seed")):
            seed_items.append(item)
        else:
            p2_items.append(item)

    list_relations = getattr(repo, "list_area_paper_relations", None)
    all_relations = list(list_relations(area_id)) if callable(list_relations) else []

    seed_items.sort(key=_sort_key_newest_first, reverse=True)
    seed_items = seed_items[: max(0, max_seed_papers)]
    p2_items = select_diverse_t2_papers(
        p2_items,
        seed_items,
        all_relations,
        max_p2_papers=max_p2_papers,
    )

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
    paper_relations = [
        rel
        for rel in all_relations
        if str(rel.get("source_work_id") or "") in valid_work_ids
        and str(rel.get("target_work_id") or "") in valid_work_ids
    ]

    all_questions = repo.list_area_questions(area_id)
    active_frontier_questions = [
        q
        for q in all_questions
        if str(q.get("status") or "open") in _ACTIVE_QUESTION_STATUSES
    ]

    all_synth_questions_for_headings = synthesis_questions
    if not all_synth_questions_for_headings and target == "frontier":
        list_synth = getattr(repo, "list_area_synthesis_questions", None)
        if callable(list_synth):
            all_synth_questions_for_headings = list(
                list_synth(area_id, active_only=False) or []
            )
    synth_question_texts = {
        str(q["id"]): str(q.get("question_text") or q.get("key") or q["id"])
        for q in all_synth_questions_for_headings
        if q.get("id") is not None
    }

    answers_saved = 0
    fresh_stage1_answers: list[dict[str, Any]] = []
    if target in ("all", "insights") and synthesis_questions:
        synth_kwargs: dict[str, Any] = {
            "model": insights_model,
            "thinking_level": insights_thinking,
        }
        if llm_prompts:
            synth_kwargs["prompts"] = llm_prompts
        if paper_relations:
            synth_kwargs["paper_relations"] = paper_relations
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
            synthesis_questions=synthesis_questions,
        )
        fresh_stage1_answers = [ans.model_dump() for ans in filtered_answers]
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
        logger.info(
            "Stage 1 synthesis for area %s saved %d/%d answers",
            area_id,
            answers_saved,
            len(synthesis_questions),
        )
        if synthesis_questions and answers_saved == 0:
            logger.warning(
                "Stage 1 synthesis returned %d raw answers for area %s but saved 0 "
                "(valid_question_ids=%s).",
                len(batch.answers),
                area_id,
                sorted(valid_question_ids),
            )

    question_mutations_applied = 0
    if target in ("all", "frontier"):
        stage1_answers_for_stage2 = fresh_stage1_answers
        if target == "frontier":
            latest_getter = getattr(repo, "list_latest_area_synthesis_answers", None)
            if callable(latest_getter):
                stage1_answers_for_stage2 = list(latest_getter(area_id) or [])
        area_decomposition_markdown = _format_decomposition_markdown(
            stage1_answers_for_stage2, synth_question_texts
        )

        query_config = area.get("query_config") if isinstance(area.get("query_config"), dict) else {}
        question_horizon = str(query_config.get("question_horizon") or "project").strip()
        raw_constraints = query_config.get("frontier_constraints")
        frontier_constraints = (
            [str(c).strip() for c in raw_constraints if str(c).strip()]
            if isinstance(raw_constraints, list)
            else []
        )

        pinned_examples = [
            {
                "id": q.get("id"),
                "question_text": q.get("question_text"),
                "archetype": q.get("archetype"),
                "impact_score": q.get("impact_score"),
                "feasibility_score": q.get("feasibility_score"),
                "first_wedge": q.get("first_wedge"),
            }
            for q in all_questions
            if bool(q.get("is_pinned"))
        ]
        dismissed_boundaries = [
            {
                "id": q.get("id"),
                "question_text": q.get("question_text"),
                "boundary_reason": q.get("boundary_reason"),
            }
            for q in all_questions
            if str(q.get("status") or "") == "dismissed"
        ]

        excluded_getter = getattr(repo, "list_area_excluded_boundaries", None)
        excluded_rows = (
            list(excluded_getter(area_id, limit=20) or []) if callable(excluded_getter) else []
        )
        excluded_boundary_papers = [
            {
                "work_id": row.get("work_id"),
                "title": (row.get("works") or {}).get("title")
                if isinstance(row.get("works"), dict)
                else None,
                "exclude_reason": row.get("exclude_reason"),
            }
            for row in excluded_rows
        ]

        duplicate_pairs = compute_duplicate_question_pairs(
            active_frontier_questions, threshold=0.80
        )
        pareto_hull_summary = compute_pareto_hull_summary(active_frontier_questions)

        frontier_kwargs: dict[str, Any] = {
            "model": frontier_model,
            "thinking_level": frontier_thinking,
            "question_horizon": question_horizon,
            "pareto_hull_summary": pareto_hull_summary,
        }
        if llm_prompts:
            frontier_kwargs["prompts"] = llm_prompts
        if paper_relations:
            frontier_kwargs["paper_relations"] = paper_relations
        if area_decomposition_markdown:
            frontier_kwargs["area_decomposition_markdown"] = area_decomposition_markdown
        if frontier_constraints:
            frontier_kwargs["frontier_constraints"] = frontier_constraints
        if pinned_examples:
            frontier_kwargs["pinned_examples"] = pinned_examples
        if dismissed_boundaries:
            frontier_kwargs["dismissed_boundaries"] = dismissed_boundaries
        if excluded_boundary_papers:
            frontier_kwargs["excluded_boundary_papers"] = excluded_boundary_papers
        if duplicate_pairs:
            frontier_kwargs["duplicate_pairs"] = duplicate_pairs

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
            work_published_dates = {
                str(item["work_id"]): (
                    item["work"].get("published_at")
                    if isinstance(item.get("work"), dict)
                    else None
                )
                for item in (seed_items + p2_items)
                if item.get("work_id") is not None
            }
            work_embeddings = {
                str(item["work_id"]): vec
                for item in (seed_items + p2_items)
                if item.get("work_id") is not None
                and isinstance(item.get("work"), dict)
                and (vec := parse_vector(item["work"].get("embedding"))) is not None
            }
            apply_kwargs: dict[str, Any] = {
                "work_id": None,
                "mutations": raw_muts,
                "embed_fn": getattr(gemini, "embed_text", None),
                "valid_work_ids": valid_work_ids,
            }
            if work_published_dates:
                apply_kwargs["work_published_dates"] = work_published_dates
            if work_embeddings:
                apply_kwargs["work_embeddings"] = work_embeddings
            try:
                applied = apply_mutations(area_id, **apply_kwargs)
            except TypeError:
                # Backward compatibility for simple stubs without v2 kwargs
                apply_kwargs.pop("work_published_dates", None)
                apply_kwargs.pop("work_embeddings", None)
                applied = apply_mutations(area_id, **apply_kwargs)
            question_mutations_applied = len(applied) if isinstance(applied, list) else 0

    mark_synthesized = getattr(repo, "update_area_last_synthesized", None)
    if callable(mark_synthesized):
        mark_synthesized(area_id)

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
        "thinking_level_used": insights_thinking if target != "frontier" else frontier_thinking,
    }


def run_area_synthesis(
    repo: SkimRepository,
    gemini: GeminiClient,
    settings: Settings,
    area_id: str | None = None,
    target: str = "all",
    model_override: str | None = None,
    thinking_level_override: str | None = None,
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
                    thinking_level_override=thinking_level_override,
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
