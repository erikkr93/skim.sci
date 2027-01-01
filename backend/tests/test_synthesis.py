"""Unit tests for area-wide synthesis pipeline, Gemini prompts, repo helpers, and CLI."""

from __future__ import annotations

import json
from datetime import date
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock, patch

import pytest

from app.cli import _build_parser, main
from app.db import SkimRepository, _compute_momentum_score, _extract_v2_fields
from app.gemini_client import GeminiClient, _salvage_truncated_list_output
from app.models import (
    AreaRefinementOutput,
    AreaSynthesisAnswerOutput,
    AreaSynthesisBatchOutput,
    BackfillAnswersOutput,
    BridgeRecipeOutput,
    ChildQuestionSpec,
    DeepAnalysisOutput,
    EvidenceLinkOutput,
    FindingsStructured,
    FrontierSynthesisOutput,
    FullTextResult,
    PaperQuestionAnswerOutput,
    QuestionMutation,
    snap_half_step,
)
from app.pipelines.synthesis import (
    _filter_synthesis_answers,
    compute_duplicate_question_pairs,
    compute_pareto_hull_summary,
    run_area_synthesis,
    select_diverse_t2_papers,
    synthesize_area_overview,
)
from app.prompts import DEFAULT_PROMPTS, resolve_prompt


def _make_settings(**overrides: Any) -> Any:
    defaults: dict[str, Any] = {
        "supabase_url": "https://example.supabase.co",
        "supabase_service_role_key": "test-service-key",
        "gemini_api_key": "test-gemini-key",
        "gemini_triage_model": "gemini-2.5-flash",
        "gemini_analysis_model": "gemini-2.5-flash",
        "gemini_embedding_model": "gemini-embedding-001",
        "embedding_dimensions": 768,
    }
    defaults.update(overrides)
    return SimpleNamespace(**defaults)


class _FakeSynthesisRepo:
    def __init__(self) -> None:
        self.areas: list[dict[str, Any]] = []
        self.synthesis_questions: dict[str, list[dict[str, Any]]] = {}
        self.extraction_questions: dict[str, list[dict[str, Any]]] = {}
        self.included_details: dict[str, list[dict[str, Any]]] = {}
        self.frontier_questions: dict[str, list[dict[str, Any]]] = {}
        self.saved_batches: list[dict[str, Any]] = []
        self.mutation_calls: list[dict[str, Any]] = []
        self.llm_settings: dict[str, dict[str, dict[str, str]]] = {}

    def get_user_llm_settings(self, user_id: str) -> dict[str, dict[str, str]]:
        return self.llm_settings.get(user_id, {"models": {}, "prompts": {}})

    def apply_question_mutations(
        self,
        area_id: str,
        work_id: str | None = None,
        mutations: list[QuestionMutation] | None = None,
        embed_fn: Any = None,
        *,
        valid_work_ids: set[str] | None = None,
    ) -> list[dict[str, Any]]:
        muts = list(mutations or [])
        self.mutation_calls.append(
            {
                "area_id": area_id,
                "work_id": work_id,
                "mutations": muts,
                "embed_fn": embed_fn,
                "valid_work_ids": valid_work_ids,
            }
        )
        return [{"action": m.action, "question_text": m.question_text} for m in muts]

    def list_active_areas(self, area_id: str | None = None) -> list[dict[str, Any]]:
        if area_id is not None:
            return [a for a in self.areas if a["id"] == area_id]
        return list(self.areas)

    def list_area_synthesis_questions(
        self,
        area_id: str,
        active_only: bool = True,
    ) -> list[dict[str, Any]]:
        rows = self.synthesis_questions.get(area_id, [])
        if active_only:
            return [r for r in rows if r.get("is_active", True)]
        return list(rows)

    def list_area_extraction_questions(
        self,
        area_id: str,
        active_only: bool = True,
    ) -> list[dict[str, Any]]:
        rows = self.extraction_questions.get(area_id, [])
        if active_only:
            return [r for r in rows if r.get("is_active", True)]
        return list(rows)

    def list_area_included_with_details(self, area_id: str) -> list[dict[str, Any]]:
        return list(self.included_details.get(area_id, []))

    def list_area_questions(self, area_id: str) -> list[dict[str, Any]]:
        return list(self.frontier_questions.get(area_id, []))

    def save_area_synthesis_answers(
        self,
        area_id: str,
        answers: list[AreaSynthesisAnswerOutput],
        seed_count: int,
        priority2_count: int,
        model_used: str,
    ) -> list[dict[str, Any]]:
        batch = {
            "area_id": area_id,
            "answers": list(answers),
            "seed_count": seed_count,
            "priority2_count": priority2_count,
            "model_used": model_used,
        }
        self.saved_batches.append(batch)
        return [a.model_dump() for a in answers]


def test_synthesize_area_overview_prioritizes_seeds_and_filters_citations() -> None:
    repo = _FakeSynthesisRepo()
    area = {"id": "area-1", "name": "Protein Design", "description": "De novo design."}
    repo.synthesis_questions["area-1"] = [
        {
            "id": "sq-1",
            "question_text": "What are the recent major findings?",
            "is_active": True,
        },
        {
            "id": "sq-2",
            "question_text": "What are the open questions?",
            "is_active": True,
        },
    ]
    repo.extraction_questions["area-1"] = [
        {"id": "eq-1", "label": "Methods", "key": "methods_used", "is_active": True}
    ]
    repo.frontier_questions["area-1"] = [
        {"id": "fq-1", "question_text": "Can backbones generalize?", "status": "open"}
    ]
    repo.included_details["area-1"] = [
        {
            "area_id": "area-1",
            "work_id": "p2-old",
            "priority": 2,
            "is_seed": False,
            "work": {"id": "p2-old", "title": "Old P2", "published_at": "2025-01-01"},
            "analysis": {"main_findings_summary": "Older P2 finding."},
            "answers": [],
        },
        {
            "area_id": "area-1",
            "work_id": "p2-new",
            "priority": 2,
            "is_seed": False,
            "work": {"id": "p2-new", "title": "New P2", "published_at": "2026-10-01"},
            "analysis": {"main_findings_summary": "Newer P2 finding."},
            "answers": [],
        },
        {
            "area_id": "area-1",
            "work_id": "seed-old",
            "priority": 1,
            "is_seed": True,
            "work": {"id": "seed-old", "title": "Old Seed", "published_at": "2024-05-01"},
            "analysis": {"main_findings_summary": "Foundational seed."},
            "answers": [
                {"question_id": "eq-1", "answer_text": "SE(3) diffusion.", "confidence": "high"}
            ],
        },
        {
            "area_id": "area-1",
            "work_id": "seed-new",
            "priority": 1,
            "is_seed": False,  # priority == 1 alone marks as P1 seed
            "work": {"id": "seed-new", "title": "New Seed", "published_at": "2026-08-01"},
            "analysis": {"main_findings_summary": "Latest seed."},
            "answers": [],
        },
    ]

    gemini = MagicMock()
    gemini.synthesize_area.return_value = AreaSynthesisBatchOutput(
        answers=[
            AreaSynthesisAnswerOutput(
                question_id="sq-1",
                answer_markdown="Diffusion anchors the field.",
                cited_work_ids=["seed-new", "p2-new", "hallucinated-id", "seed-new", "p2-old"],
            ),
            AreaSynthesisAnswerOutput(
                question_id="sq-unknown",
                answer_markdown="Should be dropped.",
                cited_work_ids=["seed-new"],
            ),
            AreaSynthesisAnswerOutput(
                question_id="sq-2",
                answer_markdown="   ",  # empty body must be dropped
                cited_work_ids=["seed-new"],
            ),
        ]
    )

    result = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(),
        max_seed_papers=100,
        max_p2_papers=1,  # drops p2-old!
    )

    assert result["status"] == "completed"
    assert result["answers_saved"] == 1
    assert result["seed_count"] == 2
    assert result["priority2_count"] == 1

    call_kw = gemini.synthesize_area.call_args.kwargs
    # Seeds sorted newest first; P2 capped to 1 newest paper
    assert [p["work_id"] for p in call_kw["seed_papers"]] == ["seed-new", "seed-old"]
    assert [p["work_id"] for p in call_kw["priority2_papers"]] == ["p2-new"]
    # Extraction answer enriched with human label
    assert call_kw["seed_papers"][1]["answers"][0]["label"] == "Methods"

    # Saved citations exclude hallucinated-id, duplicates, AND capped-out p2-old
    assert len(repo.saved_batches) == 1
    saved = repo.saved_batches[0]
    assert saved["seed_count"] == 2
    assert saved["priority2_count"] == 1
    assert saved["model_used"] == "gemini-2.5-flash"
    assert len(saved["answers"]) == 1
    assert saved["answers"][0].question_id == "sq-1"
    assert saved["answers"][0].cited_work_ids == ["seed-new", "p2-new"]


def test_default_prompts_has_all_canonical_keys() -> None:
    expected_keys = {
        "expand_area_query_system",
        "expand_area_query_task",
        "refine_area_scope_system",
        "refine_area_scope_task",
        "triage_card_system",
        "triage_card_task",
        "analyze_paper_system",
        "analyze_paper_task",
        "backfill_extraction_system",
        "backfill_extraction_task",
        "synthesize_area_system",
        "synthesize_area_task",
        "synthesize_frontier_system",
        "synthesize_frontier_task",
        "area_chat_system",
        "frontier_chat_system",
    }
    assert set(DEFAULT_PROMPTS.keys()) == expected_keys
    for key in expected_keys:
        assert isinstance(DEFAULT_PROMPTS[key], str)
        assert DEFAULT_PROMPTS[key].strip()

    assert resolve_prompt(None, "area_chat_system") == DEFAULT_PROMPTS["area_chat_system"]
    assert (
        resolve_prompt({"area_chat_system": "   "}, "area_chat_system")
        == DEFAULT_PROMPTS["area_chat_system"]
    )
    assert (
        resolve_prompt({"area_chat_system": "  Custom prompt.  "}, "area_chat_system")
        == "Custom prompt."
    )


def test_synthesize_area_overview_skips_when_empty() -> None:
    repo = _FakeSynthesisRepo()
    gemini = MagicMock()
    area = {"id": "area-empty", "name": "Empty Area", "description": "None yet."}

    for target in ("all", "insights", "frontier"):
        res_no_papers = synthesize_area_overview(
            area,
            repo,  # type: ignore[arg-type]
            gemini,
            _make_settings(),
            target=target,
        )
        assert res_no_papers["status"] == "skipped"
        assert res_no_papers["reason"] == "no_included_papers"
        assert res_no_papers["target"] == target
    gemini.synthesize_area.assert_not_called()
    gemini.synthesize_frontier_questions.assert_not_called()

    repo.included_details["area-empty"] = [
        {"area_id": "area-empty", "work_id": "w-1", "priority": 1, "is_seed": True, "work": {}}
    ]
    res_no_q = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(),
        target="insights",
    )
    assert res_no_q["status"] == "skipped"
    assert res_no_q["reason"] == "no_synthesis_questions"
    gemini.synthesize_area.assert_not_called()

    with pytest.raises(ValueError, match="Invalid synthesis target"):
        synthesize_area_overview(
            area,
            repo,  # type: ignore[arg-type]
            gemini,
            _make_settings(),
            target="invalid",
        )
    with pytest.raises(ValueError, match="Invalid synthesis target"):
        run_area_synthesis(repo, gemini, _make_settings(), target="invalid")  # type: ignore[arg-type]


def test_synthesize_area_overview_targets_and_llm_settings() -> None:
    repo = _FakeSynthesisRepo()
    area = {
        "id": "area-1",
        "user_id": "user-1",
        "name": "Protein Design",
        "description": "De novo design.",
    }
    repo.llm_settings["user-1"] = {
        "models": {
            "synthesis": "gemini-synth-custom",
            "frontier": "gemini-frontier-custom",
        },
        "prompts": {
            "synthesize_area_system": "Custom synth sys",
            "synthesize_frontier_system": "Custom frontier sys",
        },
    }
    repo.included_details["area-1"] = [
        {
            "area_id": "area-1",
            "work_id": "seed-1",
            "priority": 1,
            "is_seed": True,
            "work": {"id": "seed-1", "title": "Seed 1", "published_at": "2026-01-01"},
        },
        {
            "area_id": "area-1",
            "work_id": "p2-1",
            "priority": 2,
            "is_seed": False,
            "work": {"id": "p2-1", "title": "P2 1", "published_at": "2026-02-01"},
        },
    ]
    repo.frontier_questions["area-1"] = [
        {"id": "fq-1", "question_text": "Open Q?", "status": "open", "momentum_score": 2.0}
    ]

    gemini = MagicMock()
    mut = QuestionMutation(
        action="add_evidence",
        question_id="fq-1",
        question_text="Open Q?",
        summary="Seed 1 adds evidence.",
        supporting_work_id="seed-1",
    )
    gemini.synthesize_frontier_questions.return_value = FrontierSynthesisOutput(
        question_mutations=[mut]
    )

    # target="frontier" succeeds even with zero synthesis_questions
    res_frontier = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(),
        target="frontier",
    )
    assert res_frontier["status"] == "completed"
    assert res_frontier["target"] == "frontier"
    assert res_frontier["answers_saved"] == 0
    assert res_frontier["question_mutations_applied"] == 1
    assert res_frontier["frontier_model_used"] == "gemini-frontier-custom"
    gemini.synthesize_area.assert_not_called()
    f_kw = gemini.synthesize_frontier_questions.call_args.kwargs
    assert f_kw["model"] == "gemini-frontier-custom"
    assert f_kw["prompts"]["synthesize_frontier_system"] == "Custom frontier sys"
    assert repo.mutation_calls[0]["work_id"] is None
    assert repo.mutation_calls[0]["valid_work_ids"] == {"seed-1", "p2-1"}

    # model_override beats user_llm_settings for insights target
    repo.synthesis_questions["area-1"] = [
        {"id": "sq-1", "question_text": "Summary?", "is_active": True}
    ]
    gemini.synthesize_area.return_value = AreaSynthesisBatchOutput(
        answers=[
            AreaSynthesisAnswerOutput(
                question_id="sq-1",
                answer_markdown="Answer.",
                cited_work_ids=["seed-1"],
            )
        ]
    )
    gemini.synthesize_frontier_questions.reset_mock()
    res_insights = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(),
        target="insights",
        model_override="gemini-3.1-pro-preview",
    )
    assert res_insights["status"] == "completed"
    assert res_insights["answers_saved"] == 1
    assert res_insights["question_mutations_applied"] == 0
    assert res_insights["model_used"] == "gemini-3.1-pro-preview"
    gemini.synthesize_frontier_questions.assert_not_called()
    assert gemini.synthesize_area.call_args.kwargs["model"] == "gemini-3.1-pro-preview"
    assert repo.saved_batches[-1]["model_used"] == "gemini-3.1-pro-preview"


def test_run_area_synthesis_isolates_failures() -> None:
    repo = _FakeSynthesisRepo()
    repo.areas = [
        {"id": "a-fail", "name": "Failing Area", "description": "Boom"},
        {"id": "a-ok", "name": "Working Area", "description": "Ok"},
    ]
    repo.synthesis_questions["a-fail"] = [{"id": "sq-1", "question_text": "Q?", "is_active": True}]
    repo.synthesis_questions["a-ok"] = [{"id": "sq-2", "question_text": "Q?", "is_active": True}]
    repo.included_details["a-fail"] = [
        {"area_id": "a-fail", "work_id": "w-1", "priority": 1, "is_seed": True, "work": {}}
    ]
    repo.included_details["a-ok"] = [
        {"area_id": "a-ok", "work_id": "w-2", "priority": 1, "is_seed": True, "work": {}}
    ]

    gemini = MagicMock()

    def _fake_synth(**kw: Any) -> AreaSynthesisBatchOutput:
        if kw["area_name"] == "Failing Area":
            raise RuntimeError("Gemini outage")
        return AreaSynthesisBatchOutput(
            answers=[
                AreaSynthesisAnswerOutput(
                    question_id="sq-2",
                    answer_markdown="All clear.",
                    cited_work_ids=["w-2"],
                )
            ]
        )

    gemini.synthesize_area.side_effect = _fake_synth

    results = run_area_synthesis(repo, gemini, _make_settings())  # type: ignore[arg-type]
    assert len(results) == 2
    assert results[0]["status"] == "failed"
    assert "Gemini outage" in results[0]["error"]
    assert results[1]["status"] == "completed"
    assert results[1]["answers_saved"] == 1


def test_gemini_client_prompts_for_extraction_backfill_and_synthesis() -> None:
    fake_sdk = MagicMock()
    captured_calls: list[dict[str, Any]] = []

    def _fake_generate_content(**kwargs: Any) -> Any:
        captured_calls.append(kwargs)
        schema = kwargs["config"].response_schema
        if schema is DeepAnalysisOutput:
            return SimpleNamespace(
                parsed=DeepAnalysisOutput(
                    main_findings_summary="Summary",
                    findings_structured=FindingsStructured(
                        core_claim="Claim",
                        methodology="Method",
                        key_results=["r1"],
                        limitations=["l1"],
                        evidence_strength="moderate",
                    ),
                    frontier_movement_summary="Movement",
                    novelty_score=0.7,
                    question_answers=[
                        PaperQuestionAnswerOutput(
                            question_id="eq-1",
                            answer_text="Not stated.",
                            confidence="not_stated",
                        )
                    ],
                )
            )
        if schema is BackfillAnswersOutput:
            return SimpleNamespace(
                parsed=BackfillAnswersOutput(
                    question_answers=[
                        PaperQuestionAnswerOutput(
                            question_id="eq-2",
                            answer_text="Uses ImageNet.",
                            confidence="high",
                        )
                    ]
                )
            )
        return SimpleNamespace(
            parsed=AreaSynthesisBatchOutput(
                answers=[
                    AreaSynthesisAnswerOutput(
                        question_id="sq-1",
                        answer_markdown="Synthesized answer.",
                        cited_work_ids=["seed-1"],
                    )
                ]
            )
        )

    fake_sdk.models.generate_content.side_effect = _fake_generate_content
    client = GeminiClient(_make_settings(), client=fake_sdk)

    # 1. analyze_paper includes extraction_questions and not_stated guidance
    out_analysis = client.analyze_paper(
        area_name="ML",
        area_description="Machine learning",
        work={"id": "w-1", "title": "Paper", "abstract": "Abs"},
        fulltext=FullTextResult(source="none"),
        prior_papers=[],
        active_questions=[],
        extraction_questions=[
            {"id": "eq-1", "label": "Methods", "question_text": "What methods are used?"}
        ],
    )
    assert out_analysis.question_answers[0].question_id == "eq-1"
    analysis_prompt = captured_calls[-1]["contents"][0]
    assert "eq-1" in analysis_prompt
    assert "not_stated" in analysis_prompt

    # 2. backfill_extraction_answers includes prior summary and requested question
    out_backfill = client.backfill_extraction_answers(
        area_name="ML",
        area_description="Machine learning",
        work={"id": "w-1", "title": "Paper", "abstract": "Abs"},
        fulltext=FullTextResult(source="epmc_xml", text="Body text here."),
        missing_questions=[
            {"id": "eq-2", "label": "Data", "question_text": "What data are used?"}
        ],
        analysis_summary="Brief existing summary.",
    )
    assert out_backfill.question_answers[0].question_id == "eq-2"
    backfill_prompt = captured_calls[-1]["contents"][0]
    assert "Brief existing summary." in backfill_prompt
    assert "eq-2" in backfill_prompt

    # 3. synthesize_area explicitly marks [TIER 1 · DEFINING — CORE ANCHOR] as primary source
    out_synth = client.synthesize_area(
        area_name="ML",
        area_description="Machine learning",
        seed_papers=[
            {
                "work_id": "seed-1",
                "work": {"title": "Seed Paper"},
                "analysis": {"main_findings_summary": "Key seed finding."},
                "answers": [{"label": "Methods", "answer_text": "Transformer"}],
            }
        ],
        priority2_papers=[
            {
                "work_id": "p2-1",
                "work": {"title": "P2 Paper"},
                "analysis": {"main_findings_summary": "Supporting finding."},
                "answers": [],
            }
        ],
        synthesis_questions=[{"id": "sq-1", "question_text": "Major findings?"}],
        active_frontier_questions=[{"id": "fq-1", "question_text": "Open q?", "status": "open"}],
    )
    assert out_synth.answers[0].cited_work_ids == ["seed-1"]
    synth_call = captured_calls[-1]
    assert "[TIER 1 · DEFINING — CORE ANCHOR]" in synth_call["config"].system_instruction
    assert "primary source" in synth_call["config"].system_instruction.lower()
    assert "[TIER 1 · DEFINING — CORE ANCHOR]" in synth_call["contents"]
    assert "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]" in synth_call["contents"]
    assert "seed-1" in synth_call["contents"]
    assert "p2-1" in synth_call["contents"]


def test_gemini_client_synthesize_frontier_and_prompt_overrides() -> None:
    fake_sdk = MagicMock()
    captured_calls: list[dict[str, Any]] = []

    def _fake_generate_content(**kwargs: Any) -> Any:
        captured_calls.append(kwargs)
        schema = kwargs["config"].response_schema
        if schema is DeepAnalysisOutput:
            return SimpleNamespace(
                parsed=DeepAnalysisOutput(
                    main_findings_summary="Summary",
                    findings_structured=FindingsStructured(
                        core_claim="Claim",
                        methodology="Method",
                        key_results=["r1"],
                        limitations=["l1"],
                        evidence_strength="moderate",
                    ),
                    frontier_movement_summary="Movement",
                    novelty_score=0.7,
                )
            )
        return SimpleNamespace(
            parsed=FrontierSynthesisOutput(
                question_mutations=[
                    QuestionMutation(
                        action="add_evidence",
                        question_id="fq-1",
                        question_text="Can models generalize?",
                        summary="New benchmark evidence.",
                        supporting_work_id="seed-1",
                    )
                ]
            )
        )

    fake_sdk.models.generate_content.side_effect = _fake_generate_content
    settings = _make_settings(
        gemini_synthesis_model="gemini-synth-default",
        gemini_frontier_model="gemini-frontier-default",
    )
    client = GeminiClient(settings, client=fake_sdk)

    # Empty active_questions omits frontier mutation block from analyze_paper
    client.analyze_paper(
        area_name="ML",
        area_description="Machine learning",
        work={"id": "w-1", "title": "Paper", "abstract": "Abs"},
        fulltext=FullTextResult(source="none"),
        prior_papers=[],
        active_questions=[],
    )
    assert "Active scientific questions in this area" not in captured_calls[-1]["contents"][0]
    assert "empty question_mutations" in captured_calls[-1]["contents"][0]

    # synthesize_frontier_questions resolves gemini_frontier_model & custom prompts
    out = client.synthesize_frontier_questions(
        area_name="ML",
        area_description="Machine learning",
        seed_papers=[
            {
                "work_id": "seed-1",
                "work": {"title": "Seed Paper"},
                "analysis": {"main_findings_summary": "Key seed finding."},
                "answers": [],
            }
        ],
        priority2_papers=[
            {
                "work_id": "p2-1",
                "work": {"title": "P2 Paper"},
                "analysis": {"main_findings_summary": "Supporting."},
                "answers": [],
            }
        ],
        active_frontier_questions=[
            {
                "id": "fq-1",
                "question_text": "Can models generalize?",
                "status": "open",
                "momentum_score": 3.0,
                "rationale": "Core open challenge.",
            }
        ],
        prompts={
            "synthesize_frontier_system": "CUSTOM FRONTIER SYSTEM",
            "synthesize_frontier_task": "CUSTOM FRONTIER TASK",
        },
    )
    assert len(out.question_mutations) == 1
    f_call = captured_calls[-1]
    assert f_call["model"] == "gemini-frontier-default"
    assert f_call["config"].system_instruction == "CUSTOM FRONTIER SYSTEM"
    assert "CUSTOM FRONTIER TASK" in f_call["contents"]
    assert "[TIER 1 · DEFINING — CORE ANCHOR]" in f_call["contents"]
    assert "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]" in f_call["contents"]
    assert "supporting_work_id" in f_call["contents"]
    assert "fq-1" in f_call["contents"]
    assert "momentum_score" in f_call["contents"]

    # Explicit model kwarg overrides settings
    client.synthesize_frontier_questions(
        area_name="ML",
        area_description="Machine learning",
        seed_papers=[],
        priority2_papers=[],
        active_frontier_questions=[],
        model="gemini-override-model",
    )
    assert captured_calls[-1]["model"] == "gemini-override-model"


def test_repository_new_methods_query_and_upsert() -> None:
    tables: dict[str, list[dict[str, Any]]] = {
        "area_extraction_questions": [
            {
                "id": "eq-1",
                "area_id": "a1",
                "key": "methods",
                "label": "Methods",
                "question_text": "What methods?",
                "is_active": True,
                "display_order": 1,
                "created_at": "2026-01-01",
            },
            {
                "id": "eq-2",
                "area_id": "a1",
                "key": "data",
                "label": "Data",
                "question_text": "What data?",
                "is_active": True,
                "display_order": 2,
                "created_at": "2026-01-02",
            },
        ],
        "paper_question_answers": [
            {
                "id": "ans-1",
                "area_id": "a1",
                "work_id": "w-seed",
                "question_id": "eq-1",
                "answer_text": "Diffusion.",
                "confidence": "high",
            }
        ],
        "area_candidates": [
            {
                "area_id": "a1",
                "work_id": "w-p2",
                "priority": 2,
                "is_seed": False,
                "decision": "included",
                "works": {"id": "w-p2", "title": "P2 Work"},
                "scientific_areas": {"id": "a1", "name": "Area 1"},
            },
            {
                "area_id": "a1",
                "work_id": "w-seed",
                "priority": 1,
                "is_seed": True,
                "decision": "included",
                "works": {"id": "w-seed", "title": "Seed Work"},
                "scientific_areas": {"id": "a1", "name": "Area 1"},
            },
        ],
        "paper_analyses": [
            {
                "area_id": "a1",
                "work_id": "w-seed",
                "main_findings_summary": "Seed summary.",
                "status": "completed",
            }
        ],
        "area_synthesis_questions": [
            {
                "id": "sq-1",
                "area_id": "a1",
                "key": "major",
                "question_text": "Major findings?",
                "is_active": True,
                "display_order": 1,
                "created_at": "2026-01-01",
            }
        ],
        "area_synthesis_answers": [],
    }
    recorded_ops: list[tuple[str, str, Any]] = []

    class _Query:
        def __init__(self, table_name: str) -> None:
            self.table_name = table_name
            self._filters: list[tuple[str, Any]] = []
            self._op = "select"
            self._payload: Any = None

        def select(self, _cols: str) -> _Query:
            return self

        def eq(self, col: str, val: Any) -> _Query:
            self._filters.append((col, val))
            return self

        def order(self, _col: str) -> _Query:
            return self

        def upsert(self, payload: Any, on_conflict: str = "") -> _Query:
            self._op = f"upsert:{on_conflict}"
            self._payload = payload
            return self

        def insert(self, payload: Any) -> _Query:
            self._op = "insert"
            self._payload = payload
            return self

        def execute(self) -> Any:
            recorded_ops.append((self.table_name, self._op, self._payload))
            if self._op.startswith("upsert:") or self._op == "insert":
                data = self._payload if isinstance(self._payload, list) else [self._payload]
                return SimpleNamespace(data=data)
            rows = list(tables.get(self.table_name, []))
            for col, val in self._filters:
                rows = [r for r in rows if r.get(col) == val]
            return SimpleNamespace(data=rows)

    fake_sb = MagicMock()
    fake_sb.table.side_effect = _Query
    repo = SkimRepository(_make_settings(), client=fake_sb)

    # Extraction questions
    eqs = repo.list_area_extraction_questions("a1")
    assert [q["id"] for q in eqs] == ["eq-1", "eq-2"]

    # Upsert answers deduplicates by question_id
    upserted = repo.upsert_paper_question_answers(
        "a1",
        "w-seed",
        [
            PaperQuestionAnswerOutput(question_id="eq-2", answer_text="First", confidence="medium"),
            PaperQuestionAnswerOutput(question_id="eq-2", answer_text="Second", confidence="high"),
        ],
    )
    assert len(upserted) == 1
    assert upserted[0]["answer_text"] == "Second"
    assert ("paper_question_answers", "upsert:area_id,work_id,question_id") == recorded_ops[-1][:2]

    # Missing extraction answers prioritizes P1 seed first
    missing = repo.list_papers_missing_extraction_answers("a1", limit=10)
    assert [m["work_id"] for m in missing] == ["w-seed", "w-p2"]
    assert [q["id"] for q in missing[0]["missing_questions"]] == ["eq-2"]
    assert missing[0]["analysis_summary"] == "Seed summary."
    assert [q["id"] for q in missing[1]["missing_questions"]] == ["eq-1", "eq-2"]

    # Synthesis questions & snapshot insert
    sqs = repo.list_area_synthesis_questions("a1")
    assert [q["id"] for q in sqs] == ["sq-1"]
    saved_synth = repo.save_area_synthesis_answers(
        "a1",
        [
            AreaSynthesisAnswerOutput(
                question_id="sq-1",
                answer_markdown="Findings.",
                cited_work_ids=["w-seed", "w-seed"],
            )
        ],
        seed_count=1,
        priority2_count=1,
        model_used="gemini-2.5-flash",
    )
    assert saved_synth[0]["cited_work_ids"] == ["w-seed"]
    assert saved_synth[0]["seed_count"] == 1
    assert saved_synth[0]["priority2_count"] == 1

    # Included with details joins analysis + answers + priority
    details = repo.list_area_included_with_details("a1")
    by_id = {d["work_id"]: d for d in details}
    assert by_id["w-seed"]["priority"] == 1
    assert by_id["w-seed"]["is_seed"] is True
    assert by_id["w-seed"]["analysis"]["main_findings_summary"] == "Seed summary."
    assert len(by_id["w-seed"]["answers"]) == 1
    assert by_id["w-p2"]["priority"] == 2
    assert by_id["w-p2"]["analysis"] is None


def test_repository_llm_settings_and_supporting_work_id() -> None:
    events: list[dict[str, Any]] = []
    select_calls = 0

    class _Query:
        def __init__(self, table_name: str) -> None:
            self.table_name = table_name
            self._op = "select"
            self._payload: Any = None
            self._filters: dict[str, Any] = {}

        def select(self, _cols: str) -> _Query:
            return self

        def eq(self, col: str, val: Any) -> _Query:
            self._filters[col] = val
            return self

        def limit(self, _n: int) -> _Query:
            return self

        def insert(self, payload: Any) -> _Query:
            self._op = "insert"
            self._payload = payload
            return self

        def upsert(self, payload: Any, on_conflict: str = "") -> _Query:
            self._op = f"upsert:{on_conflict}"
            self._payload = payload
            return self

        def update(self, payload: Any) -> _Query:
            self._op = "update"
            self._payload = payload
            return self

        def execute(self) -> Any:
            nonlocal select_calls
            if self.table_name == "user_llm_settings":
                select_calls += 1
                return SimpleNamespace(
                    data=[
                        {
                            "models": {
                                "synthesis": "  gemini-3.1-pro-preview  ",
                                "chat": "   ",
                                "bad": 123,
                            },
                            "prompts": {
                                "area_chat_system": "  Concise mode. ",
                                "frontier_chat_system": "",
                            },
                            "thinking_levels": {
                                "synthesis": "  XHIGH  ",
                                "frontier": "high",
                                "empty": "   ",
                            },
                        }
                    ]
                )
            if self.table_name == "scientific_questions" and self._op == "insert":
                row = {"id": "q-new", **self._payload}
                return SimpleNamespace(data=[row])
            if self.table_name == "question_events" and self._op == "insert":
                events.append(dict(self._payload))
                return SimpleNamespace(data=[self._payload])
            return SimpleNamespace(data=[])

    fake_sb = MagicMock()
    fake_sb.table.side_effect = _Query
    repo = SkimRepository(_make_settings(), client=fake_sb)

    assert repo.get_user_llm_settings("   ") == {
        "models": {},
        "prompts": {},
        "thinking_levels": {},
    }
    loaded_1 = repo.get_user_llm_settings("user-1")
    loaded_2 = repo.get_user_llm_settings("user-1")
    assert select_calls == 1  # cached
    assert loaded_1 == loaded_2
    assert loaded_1 == {
        "models": {"synthesis": "gemini-3.1-pro-preview"},
        "prompts": {"area_chat_system": "Concise mode."},
        "thinking_levels": {"synthesis": "xhigh", "frontier": "high"},
    }

    # Missing table / exception falls back safely
    err_sb = MagicMock()
    err_sb.table.side_effect = RuntimeError("table missing")
    err_repo = SkimRepository(_make_settings(), client=err_sb)
    assert err_repo.get_user_llm_settings("user-x") == {
        "models": {},
        "prompts": {},
        "thinking_levels": {},
    }

    # apply_question_mutations validates supporting_work_id against valid_work_ids
    repo.apply_question_mutations(
        "area-1",
        work_id=None,
        mutations=[
            QuestionMutation(
                action="create",
                question_text="Valid supporting work?",
                summary="Supported by seed-1.",
                supporting_work_id="seed-1",
            ),
            QuestionMutation(
                action="create",
                question_text="Invalid supporting work?",
                summary="Hallucinated ID.",
                supporting_work_id="hallucinated-id",
            ),
        ],
        valid_work_ids={"seed-1"},
    )
    assert events[0]["work_id"] == "seed-1"
    assert events[1]["work_id"] is None


def test_cli_synthesize_subcommand_and_exit_code(capsys: Any) -> None:
    parser = _build_parser()
    parsed = parser.parse_args(
        [
            "synthesize",
            "--area-id",
            "area-42",
            "--target",
            "frontier",
            "--model",
            "gemini-3.1-pro-preview",
        ]
    )
    assert parsed.command == "synthesize"
    assert parsed.area_id == "area-42"
    assert parsed.target == "frontier"
    assert parsed.model == "gemini-3.1-pro-preview"

    fake_runtime = (_make_settings(), MagicMock(), MagicMock(), MagicMock())
    synth_mock = MagicMock(
        return_value=[{"area_id": "area-42", "status": "completed", "answers_saved": 2}]
    )
    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch("app.pipelines.synthesis.run_area_synthesis", synth_mock),
    ):
        rc = main(
            [
                "synthesize",
                "--area-id",
                "area-42",
                "--target",
                "frontier",
                "--model",
                "gemini-3.1-pro-preview",
            ]
        )
    assert rc == 0
    assert synth_mock.call_args.kwargs["target"] == "frontier"
    assert synth_mock.call_args.kwargs["model_override"] == "gemini-3.1-pro-preview"
    payload = json.loads(capsys.readouterr().out)
    assert payload["command"] == "synthesize"
    assert payload["runs_count"] == 1

    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch(
            "app.pipelines.synthesis.run_area_synthesis",
            return_value=[{"area_id": "area-42", "status": "failed", "error": "boom"}],
        ),
    ):
        rc_fail = main(["synthesize"])
    assert rc_fail == 1


def test_cli_analyze_and_run_daily_do_not_call_synthesis(capsys: Any) -> None:
    fake_runtime = (_make_settings(), MagicMock(), MagicMock(), MagicMock())
    synth_mock = MagicMock()
    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch(
            "app.pipelines.analysis.run_pending_analyses",
            return_value=[{"area_id": "a1", "work_id": "w1", "status": "completed"}],
        ),
        patch("app.pipelines.analysis.backfill_missing_extraction_answers", return_value=[]),
        patch("app.pipelines.discovery.run_all_areas_discovery", return_value=[]),
        patch("app.pipelines.synthesis.run_area_synthesis", synth_mock),
    ):
        assert main(["analyze"]) == 0
        analyze_out = json.loads(capsys.readouterr().out)
        assert analyze_out["synthesize"] == {"runs_count": 0, "runs": []}

        assert main(["run-daily"]) == 0
        daily_out = json.loads(capsys.readouterr().out)
        assert daily_out["synthesize"] == {"runs_count": 0, "runs": []}

    synth_mock.assert_not_called()


def test_gemini_client_omits_temperature_for_gemini_4_models() -> None:
    fake_sdk = MagicMock()
    captured_configs: list[tuple[str, Any]] = []

    def _fake_generate_content(**kwargs: Any) -> Any:
        captured_configs.append((kwargs["model"], kwargs["config"]))
        return SimpleNamespace(parsed=AreaSynthesisBatchOutput(answers=[]))

    fake_sdk.models.generate_content.side_effect = _fake_generate_content
    client = GeminiClient(_make_settings(), client=fake_sdk)

    for model_id in ("gemini-4-carbon", "gemini-4-neon", "gemini-helium", "gemini-3.5-flash-lite"):
        client.synthesize_area(
            area_name="ML",
            area_description="Machine learning",
            seed_papers=[],
            priority2_papers=[],
            synthesis_questions=[{"id": "sq-1", "question_text": "Major findings?"}],
            active_frontier_questions=[],
            model=model_id,
        )

    assert len(captured_configs) == 4
    assert captured_configs[0][0] == "gemini-4-carbon"
    assert captured_configs[0][1].temperature is None
    assert captured_configs[1][0] == "gemini-4-neon"
    assert captured_configs[1][1].temperature is None
    assert captured_configs[2][0] == "gemini-helium"
    assert captured_configs[2][1].temperature is None
    assert captured_configs[3][0] == "gemini-3.5-flash-lite"
    assert captured_configs[3][1].temperature == 0.2


def test_gemini_client_suggest_area_refinement_formats_feedback_and_guidance() -> None:
    fake_sdk = MagicMock()
    captured_calls: list[dict[str, Any]] = []

    def _fake_generate_content(**kwargs: Any) -> Any:
        captured_calls.append(kwargs)
        return SimpleNamespace(
            parsed=AreaRefinementOutput(
                description="Refined scope focusing on equivariant diffusion backbones.",
                search_queries=["equivariant protein diffusion", "SE(3) flow matching protein"],
                keywords=["SE(3) diffusion", "protein backbone design"],
                arxiv_categories=["q-bio.BM"],
                biorxiv_categories=["bioinformatics"],
                exclude_terms=["clinical trial"],
                rationale="Anchored on seed backbone generation papers and excluded trials.",
            )
        )

    fake_sdk.models.generate_content.side_effect = _fake_generate_content
    client = GeminiClient(_make_settings(), client=fake_sdk)

    long_abs = "A" * 500
    out = client.suggest_area_refinement(
        area_name="Protein Design",
        description="Original scope.",
        existing_config={
            "keywords": ["protein design"],
            "pending_suggestions": {"description": "should not leak"},
            "last_suggestion_fingerprint": "old-fp",
        },
        seed_works=[
            {"id": "s1", "title": "Seed Backbone Paper", "published_at": "2025-06-01", "abstract": long_abs}
        ],
        p2_included_works=[
            {"id": "p2-1", "title": "Extension Paper", "published_at": "2026-01-15", "tldr": "Helpful extension."}
        ],
        excluded_works=[
            {
                "id": "e1",
                "title": "Off-Topic Clinical Trial",
                "published_at": "2025-11-01",
                "exclude_reason": "clinical_only",
                "abstract": "Phase 2 human trial.",
            }
        ],
        user_guidance="Emphasize generative backbone design over docking.",
        prompts={"refine_area_scope_task": "CUSTOM REFINE TASK"},
    )

    assert out.search_queries == ["equivariant protein diffusion", "SE(3) flow matching protein"]
    call = captured_calls[-1]
    assert call["config"].system_instruction == DEFAULT_PROMPTS["refine_area_scope_system"]
    assert call["config"].temperature == 0.25
    prompt = call["contents"]
    assert "CUSTOM REFINE TASK" in prompt
    assert "Emphasize generative backbone design over docking." in prompt
    assert "[TIER 1 · DEFINING — CORE ANCHOR]" in prompt
    assert "Seed Backbone Paper (2025)" in prompt
    assert "A" * 347 + "..." in prompt
    assert "A" * 400 not in prompt
    assert "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]" in prompt
    assert "Extension Paper (2026)" in prompt
    assert "Helpful extension." in prompt
    assert "[NEGATIVE BOUNDARY — EXCLUDED WORK]" in prompt
    assert "[exclude_reason: clinical_only]" in prompt
    assert "pending_suggestions" not in prompt
    assert "last_suggestion_fingerprint" not in prompt


class _InMemoryDagClient:
    """Minimal in-memory Supabase table simulator supporting DAG validator unit tests."""

    def __init__(self) -> None:
        self.tables: dict[str, list[dict[str, Any]]] = {
            "scientific_questions": [],
            "question_evidence": [],
            "question_lineage": [],
            "question_events": [],
            "paper_relations": [],
            "area_synthesis_answers": [],
            "area_candidates": [],
            "scientific_areas": [],
        }
        self._seq = 0

    def next_id(self, prefix: str) -> str:
        self._seq += 1
        return f"{prefix}-{self._seq}"

    def table(self, name: str) -> Any:
        db = self

        class _Q:
            def __init__(self) -> None:
                self._op = "select"
                self._payload: Any = None
                self._on_conflict = ""
                self._filters: list[tuple[str, Any]] = []
                self._limit: int | None = None
                self._order_col: str | None = None
                self._order_desc = False

            def select(self, _cols: str) -> _Q:
                self._op = "select"
                return self

            def eq(self, col: str, val: Any) -> _Q:
                self._filters.append((col, val))
                return self

            def limit(self, n: int) -> _Q:
                self._limit = n
                return self

            def order(self, col: str, desc: bool = False) -> _Q:
                self._order_col = col
                self._order_desc = desc
                return self

            def insert(self, payload: Any) -> _Q:
                self._op = "insert"
                self._payload = payload
                return self

            def update(self, payload: Any) -> _Q:
                self._op = "update"
                self._payload = payload
                return self

            def upsert(self, payload: Any, on_conflict: str = "") -> _Q:
                self._op = "upsert"
                self._payload = payload
                self._on_conflict = on_conflict
                return self

            def _matches(self, row: dict[str, Any]) -> bool:
                return all(row.get(c) == v for c, v in self._filters)

            def execute(self) -> Any:
                rows = db.tables.setdefault(name, [])
                if self._op == "select":
                    res = [dict(r) for r in rows if self._matches(r)]
                    if self._order_col:
                        res.sort(
                            key=lambda r: str(r.get(self._order_col) or ""),
                            reverse=self._order_desc,
                        )
                    if self._limit is not None:
                        res = res[: self._limit]
                    return SimpleNamespace(data=res)
                if self._op == "insert":
                    items = self._payload if isinstance(self._payload, list) else [self._payload]
                    out: list[dict[str, Any]] = []
                    for item in items:
                        row = dict(item)
                        row.setdefault("id", db.next_id(name[:2]))
                        rows.append(row)
                        out.append(dict(row))
                    return SimpleNamespace(data=out)
                if self._op == "update":
                    out = []
                    for row in rows:
                        if self._matches(row):
                            row.update(self._payload)
                            out.append(dict(row))
                    return SimpleNamespace(data=out)
                if self._op == "upsert":
                    items = self._payload if isinstance(self._payload, list) else [self._payload]
                    keys = [k.strip() for k in self._on_conflict.split(",") if k.strip()]
                    out = []
                    for item in items:
                        match = None
                        if keys:
                            for existing in rows:
                                if all(existing.get(k) == item.get(k) for k in keys):
                                    match = existing
                                    break
                        if match is not None:
                            match.update(item)
                            out.append(dict(match))
                        else:
                            row = dict(item)
                            row.setdefault("id", db.next_id(name[:2]))
                            rows.append(row)
                            out.append(dict(row))
                    return SimpleNamespace(data=out)
                return SimpleNamespace(data=[])

        return _Q()


def test_gemini_client_thinking_level_fallback_and_paper_formatting() -> None:
    fake_sdk = MagicMock()
    captured: list[dict[str, Any]] = []
    should_fail_first = True

    def _fake_gen(**kwargs: Any) -> Any:
        nonlocal should_fail_first
        captured.append(kwargs)
        cfg = kwargs["config"]
        if should_fail_first and cfg.thinking_config is not None:
            should_fail_first = False
            raise ValueError("thinking_level is not supported for this model")
        return SimpleNamespace(parsed=AreaSynthesisBatchOutput(answers=[]))

    fake_sdk.models.generate_content.side_effect = _fake_gen
    client = GeminiClient(_make_settings(), client=fake_sdk)

    client.synthesize_area(
        area_name="Bio",
        area_description="Biology",
        seed_papers=[
            {
                "work_id": "t1-1",
                "decided_at": "2026-01-10T00:00:00Z",
                "work": {"title": "Core Paper", "published_at": "2025-05-01", "venue": "Nature"},
                "analysis": {
                    "novelty_score": 0.9,
                    "main_findings_summary": "Core claim.",
                    "findings_structured": {
                        "core_claim": "Claim A",
                        "methodology": "Cryo-EM",
                        "key_results": ["1.8A resolution"],
                        "limitations": ["Static only"],
                        "evidence_strength": "strong",
                    },
                    "methods_tags": ["cryo-em"],
                    "datasets_tags": ["pdb"],
                },
                "answers": [],
            }
        ],
        priority2_papers=[
            {
                "work_id": "t2-1",
                "decided_at": "2026-02-01T00:00:00Z",
                "work": {"title": "Bridge Paper", "published_at": "2026-01-15", "venue": "ICLR"},
                "analysis": {
                    "novelty_score": 0.85,
                    "main_findings_summary": "Transferable method.",
                    "methods_tags": ["flow-matching"],
                    "datasets_tags": ["bindingdb"],
                },
                "answers": [],
            }
        ],
        synthesis_questions=[{"id": "sq-1", "question_text": "Regimes?"}],
        active_frontier_questions=[],
        paper_relations=[
            {
                "source_work_id": "t2-1",
                "target_work_id": "t1-1",
                "relation_type": "borrows_method",
                "explanation": "Adapts baseline.",
            }
        ],
        thinking_level="xhigh",
    )

    assert len(captured) == 2
    assert captured[0]["config"].thinking_config is not None
    assert "XHIGH" in str(captured[0]["config"].thinking_config.thinking_level)
    assert captured[1]["config"].thinking_config is None
    prompt = captured[0]["contents"]
    assert "findings_structured" in prompt
    assert "Claim A" in prompt
    assert "2026-01-10T00:00:00Z" in prompt
    assert "[Transferable Methods: flow-matching]" in prompt
    assert "[Transferable Datasets/Assays: bindingdb]" in prompt
    assert "borrows_method" in prompt


def test_select_diverse_t2_papers_three_buckets() -> None:
    t1 = [{"work_id": "t1-a", "analysis": {"methods_tags": ["diffusion"], "datasets_tags": ["d1"]}}]
    p2: list[dict[str, Any]] = []
    for i in range(10):
        month = str(i + 1).zfill(2)
        p2.append(
            {
                "work_id": f"p2-{i}",
                "work": {"published_at": f"2026-{month}-01"},
                "analysis": {
                    "novelty_score": 0.99 if i == 2 else (0.1 + i * 0.01),
                    "methods_tags": ["diffusion"],
                    "datasets_tags": ["d1"],
                },
            }
        )
    # p2-0 is oldest & low novelty, but covers an uncovered T2 method tag!
    p2[0]["analysis"]["methods_tags"] = ["quantum-monte-carlo"]
    # p2-1 is old & low novelty, but participates in a contradicts relation!
    rels = [{"source_work_id": "p2-1", "target_work_id": "t1-a", "relation_type": "contradicts"}]

    selected = select_diverse_t2_papers(p2, t1, rels, max_p2_papers=5)
    ids = [item["work_id"] for item in selected]
    assert len(ids) == 5
    assert "p2-9" in ids  # newest (bucket 1)
    assert "p2-8" in ids  # newest (bucket 1)
    assert "p2-1" in ids  # contradicts (bucket 2)
    assert "p2-2" in ids  # highest novelty (bucket 2)
    assert "p2-0" in ids  # greedy set-cover over uncovered tag (bucket 3)


def test_synthesize_stage1_to_stage2_coupling_and_thinking_level() -> None:
    class _V2FakeRepo(_FakeSynthesisRepo):
        def __init__(self) -> None:
            super().__init__()
            self.latest_answers: list[dict[str, Any]] = []
            self.relations: list[dict[str, Any]] = []
            self.excluded: list[dict[str, Any]] = []
            self.last_synth_marked: list[str] = []

        def list_area_paper_relations(self, _area_id: str) -> list[dict[str, Any]]:
            return list(self.relations)

        def list_latest_area_synthesis_answers(self, _area_id: str) -> list[dict[str, Any]]:
            return list(self.latest_answers)

        def list_area_excluded_boundaries(
            self, _area_id: str, limit: int = 20
        ) -> list[dict[str, Any]]:
            return list(self.excluded[:limit])

        def update_area_last_synthesized(self, area_id: str) -> None:
            self.last_synth_marked.append(area_id)

    repo = _V2FakeRepo()
    area = {
        "id": "area-v2",
        "user_id": "u1",
        "name": "Protein Design",
        "description": "Design",
        "query_config": {
            "question_horizon": "study",
            "frontier_constraints": ["Prefer wet-lab testable claims"],
        },
    }
    repo.llm_settings["u1"] = {
        "models": {},
        "prompts": {},
        "thinking_levels": {"synthesis": "medium", "frontier": "high"},
    }
    repo.synthesis_questions["area-v2"] = [
        {"id": "sq-1", "question_text": "Core Regimes", "is_active": True}
    ]
    repo.included_details["area-v2"] = [
        {
            "area_id": "area-v2",
            "work_id": "w1",
            "priority": 1,
            "is_seed": True,
            "work": {"id": "w1", "title": "W1", "published_at": "2026-01-01"},
        },
        {
            "area_id": "area-v2",
            "work_id": "w2",
            "priority": 2,
            "is_seed": False,
            "work": {"id": "w2", "title": "W2", "published_at": "2026-03-01"},
        },
    ]
    repo.frontier_questions["area-v2"] = [
        {
            "id": "q-pin",
            "question_text": "Pinned Q?",
            "status": "open",
            "is_pinned": True,
            "impact_score": 5,
            "feasibility_score": 4,
            "embedding": [1.0, 0.0],
        },
        {
            "id": "q-dup",
            "question_text": "Near-duplicate Q?",
            "status": "active",
            "impact_score": 3,
            "feasibility_score": 2,
            "embedding": [0.99, 0.1],
        },
        {
            "id": "q-dis",
            "question_text": "Dismissed Q?",
            "status": "dismissed",
            "boundary_reason": "Out of lab scope",
        },
    ]
    repo.excluded = [
        {
            "work_id": "ex-1",
            "exclude_reason": "clinical_only",
            "works": {"title": "Clinical Trial"},
        }
    ]
    repo.relations = [
        {
            "source_work_id": "w2",
            "target_work_id": "w1",
            "relation_type": "borrows_method",
            "explanation": "Reuses loss.",
        }
    ]

    gemini = MagicMock()
    gemini.synthesize_area.return_value = AreaSynthesisBatchOutput(
        answers=[
            AreaSynthesisAnswerOutput(
                question_id="sq-1",
                answer_markdown="Fresh Stage 1 monograph [w1].",
                cited_work_ids=["w1"],
            )
        ]
    )
    gemini.synthesize_frontier_questions.return_value = FrontierSynthesisOutput(
        question_mutations=[]
    )

    res = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(gemini_synthesis_thinking_level="xhigh"),
        target="all",
    )
    assert res["status"] == "completed"
    assert repo.last_synth_marked == ["area-v2"]
    assert gemini.synthesize_area.call_args.kwargs["thinking_level"] == "medium"
    f_kw = gemini.synthesize_frontier_questions.call_args.kwargs
    assert f_kw["thinking_level"] == "high"
    assert "Fresh Stage 1 monograph [w1]." in f_kw["area_decomposition_markdown"]
    assert f_kw["question_horizon"] == "study"
    assert f_kw["frontier_constraints"] == ["Prefer wet-lab testable claims"]
    assert f_kw["pinned_examples"][0]["id"] == "q-pin"
    assert f_kw["dismissed_boundaries"][0]["boundary_reason"] == "Out of lab scope"
    assert f_kw["excluded_boundary_papers"][0]["work_id"] == "ex-1"
    assert len(f_kw["duplicate_pairs"]) == 1
    assert f_kw["pareto_hull_summary"]["non_dominated_frontier"][0]["id"] == "q-pin"

    # target="frontier" loads saved Stage 1 answers & respects thinking_level_override
    repo.latest_answers = [
        {"question_id": "sq-1", "answer_markdown": "Saved Stage 1 snapshot [w2]."}
    ]
    synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(gemini_synthesis_thinking_level="xhigh"),
        target="frontier",
        thinking_level_override="xhigh",
    )
    f_kw2 = gemini.synthesize_frontier_questions.call_args.kwargs
    assert f_kw2["thinking_level"] == "xhigh"
    assert "Saved Stage 1 snapshot [w2]." in f_kw2["area_decomposition_markdown"]


def test_compute_duplicate_pairs_and_pareto_hull() -> None:
    qs = [
        {"id": "q1", "question_text": "A", "impact_score": 5, "feasibility_score": 4, "embedding": [1.0, 0.0]},
        {"id": "q2", "question_text": "B", "impact_score": 3, "feasibility_score": 2, "embedding": [0.95, 0.31]},
        {"id": "q3", "question_text": "C", "impact_score": 4, "feasibility_score": 5, "embedding": [0.0, 1.0]},
        {"id": "q4", "question_text": "D"},
    ]
    pairs = compute_duplicate_question_pairs(qs, threshold=0.80)
    assert len(pairs) == 1
    assert {pairs[0]["question_id_a"], pairs[0]["question_id_b"]} == {"q1", "q2"}

    hull = compute_pareto_hull_summary(qs)
    nd_ids = {x["id"] for x in hull["non_dominated_frontier"]}
    assert nd_ids == {"q1", "q3"}
    assert hull["unscored_count"] == 1


def test_dag_validator_split_merge_bridge_pin_and_cap() -> None:
    fake_db = _InMemoryDagClient()
    fake_db.tables["scientific_questions"] = [
        {
            "id": "q-parent-split",
            "area_id": "a1",
            "question_text": "Broad question?",
            "status": "active",
            "is_pinned": False,
            "created_at": "2026-01-01T00:00:00Z",
        },
        {
            "id": "q-pin-1",
            "area_id": "a1",
            "question_text": "Pinned older?",
            "status": "open",
            "is_pinned": True,
            "created_at": "2026-01-02T00:00:00Z",
        },
        {
            "id": "q-pin-2",
            "area_id": "a1",
            "question_text": "Pinned newer?",
            "status": "open",
            "is_pinned": True,
            "created_at": "2026-02-02T00:00:00Z",
        },
        {
            "id": "q-old",
            "area_id": "a1",
            "question_text": "Unpinned old?",
            "status": "open",
            "is_pinned": False,
            "created_at": "2025-12-01T00:00:00Z",
        },
        {
            "id": "q-bridge-a",
            "area_id": "a1",
            "question_text": "T1 chassis Q?",
            "status": "active",
            "is_pinned": False,
            "impact_score": 3,
            "feasibility_score": 5,
            "created_at": "2026-01-10T00:00:00Z",
        },
        {
            "id": "q-bridge-b",
            "area_id": "a1",
            "question_text": "T2 intrusion Q?",
            "status": "open",
            "is_pinned": False,
            "impact_score": 5,
            "feasibility_score": 2,
            "created_at": "2026-01-11T00:00:00Z",
        },
    ]
    fake_db.tables["question_evidence"] = [
        {
            "id": "ev-orphan-1",
            "question_id": "q-parent-split",
            "area_id": "a1",
            "work_id": "w-orphan",
            "evidence_role": "supports",
            "polarity": "supporting",
            "confidence": 0.9,
            "finding_note": "Orphan note",
        },
        {
            "id": "ev-orphan-2",
            "question_id": "q-parent-split",
            "area_id": "a1",
            "work_id": "w-orphan",
            "evidence_role": "contradicts",
            "polarity": "contradicting",
            "confidence": 0.7,
            "finding_note": "Orphan counter-note",
        },
        {
            "id": "ev-old",
            "question_id": "q-old",
            "area_id": "a1",
            "work_id": "w1",
            "evidence_role": "motivates",
            "polarity": "supporting",
            "confidence": 0.8,
            "finding_note": "Old note",
        },
    ]

    repo = SkimRepository(_make_settings(), client=fake_db)

    def _embed(text: str) -> list[float]:
        if "Child B" in text:
            return [0.0, 1.0]
        return [1.0, 0.0]

    mutations = [
        # 1. Split parent with orphaned multi-role evidence attached to Child B (cos=1.0)
        QuestionMutation(
            action="split",
            question_id="q-parent-split",
            summary="Split into A and B.",
            children=[
                ChildQuestionSpec(question_text="Child A", impact_score=4, feasibility_score=3),
                ChildQuestionSpec(question_text="Child B", impact_score=5, feasibility_score=4),
            ],
        ),
        # 2. Blocked merge of 2 pinned questions
        QuestionMutation(
            action="merge",
            source_question_ids=["q-pin-1", "q-pin-2"],
            question_text="Should NOT merge!",
            summary="Blocked.",
        ),
        # 3. Allowed merge of 1 pinned + 1 unpinned -> single pinned MUST win survivor
        QuestionMutation(
            action="merge",
            source_question_ids=["q-old", "q-pin-1"],
            question_text="Unified pinned question?",
            summary="Merge old into pinned.",
            evidence_links=[
                EvidenceLinkOutput(
                    work_id="w1",
                    evidence_role="motivates",
                    finding_note="Refreshed hindsight note",
                )
            ],
        ),
        # 4. Blocked archive on pinned question
        QuestionMutation(action="archive", question_id="q-pin-2", summary="Should block."),
        # 5. Blocked create with only 1 work when valid_work_ids >= 2
        QuestionMutation(
            action="create",
            question_text="Single paper question?",
            summary="Should block.",
            evidence_links=[EvidenceLinkOutput(work_id="w1", finding_note="Only one paper.")],
        ),
        # 6. Blocked bridge with empty recipe
        QuestionMutation(
            action="bridge",
            parent_question_ids=["q-bridge-a", "q-bridge-b"],
            question_text="Empty recipe bridge?",
            summary="Should block.",
            bridge_recipe=BridgeRecipeOutput(t1_chassis=" ", t2_intrusion="x", dropped_leap="y"),
            evidence_links=[
                EvidenceLinkOutput(work_id="w1", finding_note="n1"),
                EvidenceLinkOutput(work_id="w2", finding_note="n2"),
            ],
        ),
        # 7. Valid bridge keeping both parents active
        QuestionMutation(
            action="bridge",
            parent_question_ids=["q-bridge-a", "q-bridge-b"],
            question_text="Pareto bridge wedge?",
            summary="Combines T1 chassis with T2 intrusion.",
            impact_score=5,
            feasibility_score=4,
            bridge_recipe=BridgeRecipeOutput(
                t1_chassis="Proven SE(3) assay",
                t2_intrusion="Flow-matching prior",
                dropped_leap="Full de novo scaffold search",
            ),
            evidence_links=[
                EvidenceLinkOutput(work_id="w1", finding_note="Chassis evidence"),
                EvidenceLinkOutput(work_id="w2", finding_note="Intrusion evidence"),
            ],
        ),
    ]

    repo.apply_question_mutations(
        "a1",
        mutations=mutations,
        embed_fn=_embed,
        valid_work_ids={"w1", "w2", "w-orphan"},
        work_published_dates={"w1": "2026-06-01", "w2": "2026-05-01", "w-orphan": "2026-04-01"},
        work_embeddings={"w-orphan": [0.0, 1.0]},
        max_active_questions=20,
    )

    qs_by_id = {q["id"]: q for q in fake_db.tables["scientific_questions"]}
    qs_by_text = {q["question_text"]: q for q in fake_db.tables["scientific_questions"]}

    # Split checks
    assert qs_by_id["q-parent-split"]["status"] == "split"
    child_b_id = qs_by_text["Child B"]["id"]
    orphan_ev = [
        ev
        for ev in fake_db.tables["question_evidence"]
        if ev["question_id"] == child_b_id and ev["work_id"] == "w-orphan"
    ]
    assert {ev["evidence_role"] for ev in orphan_ev} == {"supports", "contradicts"}
    assert len(
        [e for e in fake_db.tables["question_lineage"] if e["relation_type"] == "split_into"]
    ) == 2

    # Merge & pin guards
    assert qs_by_id["q-pin-1"]["status"] == "open"
    assert qs_by_id["q-pin-1"]["question_text"] == "Unified pinned question?"
    assert qs_by_id["q-pin-2"]["status"] == "open"  # NOT merged and NOT archived!
    assert qs_by_id["q-old"]["status"] == "merged"
    pin1_ev = [
        ev
        for ev in fake_db.tables["question_evidence"]
        if ev["question_id"] == "q-pin-1" and ev["work_id"] == "w1"
    ]
    assert pin1_ev[0]["finding_note"] == "Refreshed hindsight note"
    assert any(
        e["parent_question_id"] == "q-old"
        and e["child_question_id"] == "q-pin-1"
        and e["relation_type"] == "merged_into"
        for e in fake_db.tables["question_lineage"]
    )

    # Create floor
    assert "Single paper question?" not in qs_by_text

    # Bridge checks
    assert "Empty recipe bridge?" not in qs_by_text
    bridge_q = qs_by_text["Pareto bridge wedge?"]
    assert bridge_q["archetype"] == "pareto_bridge"
    assert bridge_q["tier_profile"] == "t1_t2_bridge"
    assert bridge_q["bridge_recipe"]["dropped_leap"] == "Full de novo scaffold search"
    assert qs_by_id["q-bridge-a"]["status"] == "active"  # stays active!
    assert qs_by_id["q-bridge-b"]["status"] == "open"  # stays active!
    bridge_edges = [
        e
        for e in fake_db.tables["question_lineage"]
        if e["child_question_id"] == bridge_q["id"] and e["relation_type"] == "bridged_into"
    ]
    assert {e["parent_question_id"] for e in bridge_edges} == {"q-bridge-a", "q-bridge-b"}


def test_dag_validator_enforces_20_question_cap_preserving_pinned() -> None:
    fake_db = _InMemoryDagClient()
    # Seed 20 unpinned low-score questions + 1 pinned ultra-low-score question
    for i in range(20):
        fake_db.tables["scientific_questions"].append(
            {
                "id": f"q-{i}",
                "area_id": "a1",
                "question_text": f"Q{i}",
                "status": "open",
                "is_pinned": False,
                "impact_score": 1 if i == 0 else 4,
                "feasibility_score": 1 if i == 0 else 4,
                "created_at": f"2026-01-{str(i + 1).zfill(2)}T00:00:00Z",
            }
        )
    fake_db.tables["scientific_questions"].append(
        {
            "id": "q-pinned-low",
            "area_id": "a1",
            "question_text": "Pinned low score",
            "status": "open",
            "is_pinned": True,
            "impact_score": 1,
            "feasibility_score": 1,
            "created_at": "2026-01-01T00:00:00Z",
        }
    )

    repo = SkimRepository(_make_settings(), client=fake_db)
    repo.apply_question_mutations(
        "a1",
        mutations=[
            QuestionMutation(
                action="add_evidence",
                question_id="q-1",
                summary="Keep active.",
                evidence_links=[EvidenceLinkOutput(work_id="w1", finding_note="Recent.")],
            )
        ],
        valid_work_ids={"w1", "w2"},
        work_published_dates={"w1": "2026-12-01"},
        max_active_questions=20,
    )

    by_id = {q["id"]: q for q in fake_db.tables["scientific_questions"]}
    active_after = [
        q for q in fake_db.tables["scientific_questions"] if q["status"] in {"open", "active"}
    ]
    assert len(active_after) == 20
    assert by_id["q-pinned-low"]["status"] == "open"  # pinned preserved!
    assert by_id["q-0"]["status"] == "archived"  # lowest unpinned archived!
    assert any(
        ev["question_id"] == "q-0" and ev["event_type"] == "archived"
        for ev in fake_db.tables["question_events"]
    )


def test_repository_v2_helpers_and_excluded_boundary_filter() -> None:
    fake_db = _InMemoryDagClient()
    fake_db.tables["area_candidates"] = [
        {
            "area_id": "a1",
            "work_id": "w-auto",
            "decision": "excluded",
            "exclude_reason": "auto_declined_low_match",
            "decided_at": "2026-03-01",
        },
        {
            "area_id": "a1",
            "work_id": "w-manual-reason",
            "decision": "excluded",
            "exclude_reason": "clinical_only",
            "decided_at": "2026-02-01",
        },
        {
            "area_id": "a1",
            "work_id": "w-manual-none",
            "decision": "excluded",
            "exclude_reason": None,
            "decided_at": "2026-04-01",
        },
    ]
    fake_db.tables["area_synthesis_answers"] = [
        {
            "area_id": "a1",
            "question_id": "sq-1",
            "answer_markdown": "Old",
            "generated_at": "2026-01-01T00:00:00Z",
        },
        {
            "area_id": "a1",
            "question_id": "sq-1",
            "answer_markdown": "New",
            "generated_at": "2026-05-01T00:00:00Z",
        },
    ]
    fake_db.tables["scientific_areas"] = [{"id": "a1", "last_synthesized_at": None}]
    fake_db.tables["paper_relations"] = [
        {"area_id": "a1", "source_work_id": "w1", "target_work_id": "w2", "relation_type": "extends"}
    ]

    repo = SkimRepository(_make_settings(), client=fake_db)
    excluded = repo.list_area_excluded_boundaries("a1", limit=10)
    assert [r["work_id"] for r in excluded] == ["w-manual-none", "w-manual-reason"]

    latest = repo.list_latest_area_synthesis_answers("a1")
    assert len(latest) == 1
    assert latest[0]["answer_markdown"] == "New"

    assert len(repo.list_area_paper_relations("a1")) == 1
    repo.update_area_last_synthesized("a1")
    assert fake_db.tables["scientific_areas"][0]["last_synthesized_at"] is not None


def test_cli_thinking_level_and_workflow_dispatch_limit(capsys: Any) -> None:
    parser = _build_parser()
    parsed = parser.parse_args(["synthesize", "--target", "all", "--thinking-level", "xhigh"])
    assert parsed.thinking_level == "xhigh"

    fake_runtime = (_make_settings(), MagicMock(), MagicMock(), MagicMock())
    synth_mock = MagicMock(return_value=[{"area_id": "a1", "status": "completed"}])
    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch("app.pipelines.synthesis.run_area_synthesis", synth_mock),
    ):
        rc = main(["synthesize", "--thinking-level", "xhigh"])
    assert rc == 0
    assert synth_mock.call_args.kwargs["thinking_level_override"] == "xhigh"
    capsys.readouterr()

    wf_path = Path(__file__).resolve().parents[2] / ".github" / "workflows" / "daily-scan.yml"
    wf_text = wf_path.read_text(encoding="utf-8")
    assert "thinking_level:" in wf_text
    assert "INPUT_THINKING_LEVEL" in wf_text
    assert "--thinking-level" in wf_text
    # Count workflow_dispatch inputs (6-space indented keys directly under inputs:)
    in_inputs = False
    input_names: list[str] = []
    for line in wf_text.splitlines():
        if line.strip() == "inputs:":
            in_inputs = True
            continue
        if in_inputs:
            if line and not line.startswith(" "):
                break
            if line.startswith("      ") and not line.startswith("        ") and line.endswith(":"):
                input_names.append(line.strip().rstrip(":"))
    assert len(input_names) == 9
    assert "thinking_level" in input_names


def test_synthesis_sets_max_output_tokens_and_falls_back_on_rejection() -> None:
    fake_sdk = MagicMock()
    captured: list[dict[str, Any]] = []
    fail_max_tokens = True

    def _fake_gen(**kwargs: Any) -> Any:
        nonlocal fail_max_tokens
        captured.append(kwargs)
        cfg = kwargs["config"]
        if fail_max_tokens and cfg.max_output_tokens is not None:
            fail_max_tokens = False
            raise ValueError("max_output_tokens is not supported by this endpoint")
        return SimpleNamespace(parsed=FrontierSynthesisOutput(question_mutations=[]))

    fake_sdk.models.generate_content.side_effect = _fake_gen
    client = GeminiClient(_make_settings(), client=fake_sdk)

    client.synthesize_frontier_questions(
        area_name="HGT",
        area_description="Horizontal gene transfer.",
        seed_papers=[],
        priority2_papers=[],
        active_frontier_questions=[],
        model="gemini-4-neon",
        thinking_level="xhigh",
    )
    assert len(captured) == 2
    assert captured[0]["config"].max_output_tokens == 65536
    assert captured[1]["config"].max_output_tokens is None

    # Stage 1 also passes max_output_tokens=65536 and includes key in synth_summary
    captured.clear()
    fake_sdk.models.generate_content.side_effect = lambda **kw: (
        captured.append(kw) or SimpleNamespace(parsed=AreaSynthesisBatchOutput(answers=[]))
    )
    client.synthesize_area(
        area_name="HGT",
        area_description="Horizontal gene transfer.",
        seed_papers=[],
        priority2_papers=[],
        synthesis_questions=[
            {"id": "sq-1", "key": "area_regimes_core", "question_text": "Regimes?"}
        ],
        active_frontier_questions=[],
        model="gemini-4-neon",
        thinking_level="xhigh",
    )
    assert captured[0]["config"].max_output_tokens == 65536
    assert "area_regimes_core" in captured[0]["contents"]
    assert "without brackets" in captured[0]["contents"]


def test_truncated_json_retries_with_stepped_down_thinking_level() -> None:
    fake_sdk = MagicMock()
    captured: list[dict[str, Any]] = []

    def _fake_gen(**kwargs: Any) -> Any:
        captured.append(kwargs)
        if len(captured) == 1:
            return SimpleNamespace(
                parsed=None,
                text='{"question_mutations": [{"action": "create", "question_text": "Q?',
                candidates=[SimpleNamespace(finish_reason="FinishReason.MAX_TOKENS")],
                usage_metadata=SimpleNamespace(thoughts_token_count=4000, candidates_token_count=8192),
            )
        return SimpleNamespace(
            parsed=None,
            text=json.dumps(
                {
                    "question_mutations": [
                        {
                            "action": "create",
                            "question_text": "How do spatial bottlenecks alter HGT?",
                            "summary": "Synthesized across two papers.",
                        }
                    ]
                }
            ),
            candidates=[SimpleNamespace(finish_reason="FinishReason.STOP")],
            usage_metadata=SimpleNamespace(thoughts_token_count=1200, candidates_token_count=200),
        )

    fake_sdk.models.generate_content.side_effect = _fake_gen
    client = GeminiClient(_make_settings(), client=fake_sdk)

    out = client.synthesize_frontier_questions(
        area_name="HGT",
        area_description="Horizontal gene transfer.",
        seed_papers=[],
        priority2_papers=[],
        active_frontier_questions=[],
        model="gemini-4-neon",
        thinking_level="xhigh",
    )
    assert len(captured) == 2
    assert "XHIGH" in str(captured[0]["config"].thinking_config.thinking_level)
    assert "HIGH" in str(captured[1]["config"].thinking_config.thinking_level)
    assert "CRITICAL OUTPUT CONSTRAINT" in captured[1]["contents"]
    assert len(out.question_mutations) == 1
    assert out.question_mutations[0].question_text == "How do spatial bottlenecks alter HGT?"


def test_salvage_truncated_list_output_recovers_complete_leading_items() -> None:
    truncated = (
        '{"question_mutations": ['
        '{"action": "create", "question_text": "First complete question?", "summary": "S1"}, '
        '{"action": "refine", "question_id": "q-1", "question_text": "Second complete?", '
        '"summary": "S2"}, '
        '{"action": "create", "question_text": "Truncated inat'
    )
    salvaged = _salvage_truncated_list_output(truncated, FrontierSynthesisOutput)
    assert salvaged is not None
    assert len(salvaged.question_mutations) == 2
    assert salvaged.question_mutations[0].question_text == "First complete question?"
    assert salvaged.question_mutations[1].question_id == "q-1"

    # Also recovers via retry path when both attempts truncate
    fake_sdk = MagicMock()
    fake_sdk.models.generate_content.side_effect = [
        SimpleNamespace(
            parsed=None,
            text=truncated,
            candidates=[SimpleNamespace(finish_reason="FinishReason.MAX_TOKENS")],
        ),
        SimpleNamespace(
            parsed=None,
            text='{"question_mutations": [{"action": "cre',
            candidates=[SimpleNamespace(finish_reason="FinishReason.MAX_TOKENS")],
        ),
    ]
    client = GeminiClient(_make_settings(), client=fake_sdk)
    out = client.synthesize_frontier_questions(
        area_name="HGT",
        area_description="Desc",
        seed_papers=[],
        priority2_papers=[],
        active_frontier_questions=[],
        model="gemini-4-neon",
        thinking_level="xhigh",
    )
    assert len(out.question_mutations) == 2

    # AreaSynthesisBatchOutput salvage
    truncated_area = (
        '{"answers": ['
        '{"question_id": "sq-1", "answer_markdown": "Body 1.", "cited_work_ids": ["w1"]}, '
        '{"question_id": "sq-2", "answer_markdown": "Cut off'
    )
    salvaged_area = _salvage_truncated_list_output(truncated_area, AreaSynthesisBatchOutput)
    assert salvaged_area is not None
    assert len(salvaged_area.answers) == 1
    assert salvaged_area.answers[0].question_id == "sq-1"


def test_filter_synthesis_answers_normalizes_question_ids_and_inline_citations() -> None:
    w1 = "8f3c1a20-1111-4444-8888-000000000001"
    w2 = "b42e9d11-2222-4444-8888-000000000002"
    synth_qs = [
        {
            "id": "e8d87da3-4073-426a-9686-4d645b3292b1",
            "key": "area_regimes_core",
            "question_text": "Core Paradigm & Regimes",
        },
        {
            "id": "c98a8789-71b0-4a1a-aecc-e097e735f5d8",
            "key": "mechanisms_consensus_arc",
            "question_text": "Established Mechanisms",
        },
    ]
    valid_qids = {q["id"] for q in synth_qs}
    filtered = _filter_synthesis_answers(
        [
            AreaSynthesisAnswerOutput(
                question_id="[e8d87da3-4073-426a-9686-4d645b3292b1]",
                answer_markdown=f"Regime shift observed [{w2.upper()}].",
                cited_work_ids=[f"[{w1}]", "hallucinated-id"],
            ),
            AreaSynthesisAnswerOutput(
                question_id="mechanisms_consensus_arc",
                answer_markdown="Mechanisms converge across scales.",
                cited_work_ids=[w1],
            ),
            AreaSynthesisAnswerOutput(
                question_id="completely-unknown",
                answer_markdown="Should be dropped.",
                cited_work_ids=[w1],
            ),
        ],
        valid_question_ids=valid_qids,
        valid_work_ids={w1, w2},
        synthesis_questions=synth_qs,
    )
    assert len(filtered) == 2
    by_qid = {a.question_id: a for a in filtered}
    first = by_qid["e8d87da3-4073-426a-9686-4d645b3292b1"]
    assert first.cited_work_ids == [w1, w2]
    assert "c98a8789-71b0-4a1a-aecc-e097e735f5d8" in by_qid


def test_frontier_prompt_parity_with_flutter_defaults() -> None:
    dart_path = Path(__file__).resolve().parents[2] / "client" / "lib" / "models" / "llm_defaults.dart"
    dart_text = dart_path.read_text(encoding="utf-8")
    for key in ("synthesize_frontier_system", "synthesize_frontier_task"):
        marker = f"key: '{key}',"
        idx = dart_text.find(marker)
        assert idx >= 0
        default_idx = dart_text.find("defaultText:", idx)
        end_idx = dart_text.find("\n  ),", default_idx)
        block = dart_text[default_idx + len("defaultText:") : end_idx]
        # Concatenate adjacent Dart string literals inside the defaultText block.
        parts: list[str] = []
        i = 0
        while i < len(block):
            if block[i] in ("'", '"'):
                quote = block[i]
                i += 1
                buf: list[str] = []
                while i < len(block) and block[i] != quote:
                    if block[i] == "\\" and i + 1 < len(block):
                        nxt = block[i + 1]
                        if nxt == "n":
                            buf.append("\n")
                        else:
                            buf.append(nxt)
                        i += 2
                    else:
                        buf.append(block[i])
                        i += 1
                i += 1
                parts.append("".join(buf))
            else:
                i += 1
        assert "".join(parts) == DEFAULT_PROMPTS[key], f"Prompt drift detected for {key}"


def test_snap_half_step_and_model_validators() -> None:
    assert snap_half_step(None) is None
    assert snap_half_step("") is None
    assert snap_half_step("   ") is None
    assert snap_half_step(4) == 4.0
    assert snap_half_step(4.5) == 4.5
    assert snap_half_step("3.5") == 3.5
    assert snap_half_step(4.3) == 4.5
    assert snap_half_step(4.24) == 4.0
    assert snap_half_step(4.25) == 4.5
    assert snap_half_step(0.2) == 1.0
    assert snap_half_step(5.9) == 5.0

    with pytest.raises(ValueError, match="Boolean"):
        snap_half_step(True)
    with pytest.raises(ValueError, match="finite"):
        snap_half_step(float("nan"))
    with pytest.raises(ValueError, match="finite"):
        snap_half_step(float("inf"))

    mut = QuestionMutation(
        action="create",
        question_text="Half-step Q?",
        impact_score=4.3,
        feasibility_score=3.74,
    )
    assert mut.impact_score == 4.5
    assert mut.feasibility_score == 3.5

    child = ChildQuestionSpec(
        question_text="Child Q?",
        impact_score="2.5",  # type: ignore[arg-type]
        feasibility_score=4.8,
    )
    assert child.impact_score == 2.5
    assert child.feasibility_score == 5.0


def test_compute_pareto_hull_summary_half_step_dominance_and_quadrants() -> None:
    qs = [
        {
            "id": "q-bridge",
            "question_text": "Bridge",
            "impact_score": 4.5,
            "feasibility_score": 3.5,
        },
        {
            "id": "q-dominated",
            "question_text": "Dominated",
            "impact_score": 4.0,
            "feasibility_score": 3.5,
        },
        {
            "id": "q-right",
            "question_text": "Right",
            "impact_score": 3.0,
            "feasibility_score": 4.0,
        },
        {
            "id": "q-left",
            "question_text": "Left",
            "impact_score": 5.0,
            "feasibility_score": 2.0,
        },
        {
            "id": "q-mid-low",
            "question_text": "MidLow",
            "impact_score": 3.0,
            "feasibility_score": 2.5,
        },
        {
            "id": "q-bool",
            "question_text": "InvalidBool",
            "impact_score": True,
            "feasibility_score": 4.0,
        },
    ]
    hull = compute_pareto_hull_summary(qs)
    nd_by_id = {x["id"]: x for x in hull["non_dominated_frontier"]}
    assert set(nd_by_id.keys()) == {"q-left", "q-bridge", "q-right"}
    assert "q-dominated" not in nd_by_id
    assert nd_by_id["q-bridge"]["impact_score"] == 4.5
    assert nd_by_id["q-bridge"]["feasibility_score"] == 3.5
    assert hull["unscored_count"] == 1
    assert hull["quadrant_counts"]["mid_bridge_zone"] == 3  # 3.5, 3.5, 2.5 all imp >= 3.0
    assert hull["quadrant_counts"]["moonshots_high_impact_low_feas"] == 1
    assert hull["quadrant_counts"]["strategic_pareto_4_5"] == 0


def test_compute_pareto_hull_summary_weak_pareto_frontier_and_short_title() -> None:
    qs = [
        {
            "id": "q-plateau",
            "short_title": "Plateau Wedge",
            "question_text": "Plateau",
            "impact_score": 5.0,
            "feasibility_score": 3.0,
        },
        {
            "id": "q-corner",
            "short_title": "Corner Winner",
            "question_text": "Corner",
            "impact_score": 5.0,
            "feasibility_score": 4.0,
        },
        {
            "id": "q-strictly-dom",
            "short_title": "Strictly Dominated",
            "question_text": "Dominated",
            "impact_score": 4.5,
            "feasibility_score": 3.5,
        },
        {
            "id": "q-other-corner",
            "short_title": "High Feas",
            "question_text": "High feas",
            "impact_score": 4.0,
            "feasibility_score": 5.0,
        },
    ]
    hull = compute_pareto_hull_summary(qs)
    strict_ids = [x["id"] for x in hull["non_dominated_frontier"]]
    weak_ids = [x["id"] for x in hull["weak_pareto_frontier"]]
    assert strict_ids == ["q-corner", "q-other-corner"]
    assert weak_ids == ["q-plateau", "q-corner", "q-other-corner"]
    assert hull["weak_pareto_frontier"][0]["short_title"] == "Plateau Wedge"


def test_extract_v2_fields_and_momentum_score_half_step() -> None:
    mut = QuestionMutation(
        action="refine",
        question_id="q-1",
        short_title="  Concise Bridge Headline  ",
        impact_score=4.5,
        feasibility_score=3.5,
    )
    fields = _extract_v2_fields(mut)
    assert fields["short_title"] == "Concise Bridge Headline"
    assert fields["impact_score"] == 4.5
    assert fields["feasibility_score"] == 3.5

    blank_mut = QuestionMutation(action="refine", question_id="q-1", short_title="   ")
    assert "short_title" not in _extract_v2_fields(blank_mut)

    child = ChildQuestionSpec(question_text="Child Q?", short_title="  Child Title ")
    assert _extract_v2_fields(child)["short_title"] == "Child Title"

    score_half = _compute_momentum_score(
        {"impact_score": 4.5, "feasibility_score": 3.5},
        evidence_rows=[],
        work_pub_dates={},
        today=date(2027, 1, 1),
    )
    assert score_half == pytest.approx(0.35 * (4.5 / 5.0) + 0.25 * (3.5 / 5.0), abs=1e-6)

    score_none = _compute_momentum_score(
        {"impact_score": None, "feasibility_score": None},
        evidence_rows=[],
        work_pub_dates={},
        today=date(2027, 1, 1),
    )
    assert score_none == 0.0
