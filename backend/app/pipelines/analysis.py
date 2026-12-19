"""Per-area deep analysis pipeline for included papers."""

from __future__ import annotations

import json
import logging
from typing import Any

from app.config import Settings
from app.db import SkimRepository
from app.fulltext.cascade import FullTextCascade
from app.gemini_client import GeminiClient
from app.models import PaperRelationOutput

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


def analyze_included_work(
    area: dict[str, Any],
    work: dict[str, Any],
    repo: SkimRepository,
    gemini: GeminiClient,
    cascade: FullTextCascade,
    settings: Settings,
) -> dict[str, Any]:
    """Run full-text acquisition and deep Gemini analysis for one included paper in an area."""
    area_id = str(area["id"])
    work_id = str(work["id"])

    repo.upsert_paper_analysis(
        area_id,
        work_id,
        {
            "status": "processing",
            "error_message": None,
            "model_used": settings.gemini_analysis_model,
        },
    )

    try:
        fulltext = cascade.fetch(work, repo)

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

        active_questions = repo.list_area_questions(area_id)

        analysis = gemini.analyze_paper(
            area_name=str(area.get("name") or ""),
            area_description=str(area.get("description") or ""),
            work=work,
            fulltext=fulltext,
            prior_papers=prior_papers,
            active_questions=active_questions,
        )

        has_fulltext_payload = bool(fulltext.text) or bool(fulltext.pdf_bytes)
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
                "model_used": settings.gemini_analysis_model,
                "error_message": None,
            },
        )

        valid_relations = _filter_relations(work_id, prior_papers, analysis.relations)
        saved_relations = (
            repo.save_paper_relations(area_id, work_id, valid_relations) if valid_relations else []
        )

        saved_mutations = (
            repo.apply_question_mutations(
                area_id,
                work_id,
                analysis.question_mutations,
                embed_fn=gemini.embed_text,
            )
            if analysis.question_mutations
            else []
        )

        return {
            "area_id": area_id,
            "work_id": work_id,
            "status": "completed",
            "analysis_depth": analysis_depth,
            "fulltext_source": fulltext.source,
            "relations_saved": len(saved_relations),
            "question_mutations_applied": len(saved_mutations),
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
                    "model_used": settings.gemini_analysis_model,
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

        result = analyze_included_work(area, work, repo, gemini, cascade, settings)
        results.append(result)

    return results
