"""Unit tests for area-wide synthesis pipeline, Gemini prompts, repo helpers, and CLI."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock, patch

import pytest

from app.cli import _build_parser, main
from app.db import SkimRepository
from app.gemini_client import GeminiClient
from app.models import (
    AreaRefinementOutput,
    AreaSynthesisAnswerOutput,
    AreaSynthesisBatchOutput,
    BackfillAnswersOutput,
    DeepAnalysisOutput,
    FindingsStructured,
    FrontierSynthesisOutput,
    FullTextResult,
    PaperQuestionAnswerOutput,
    QuestionMutation,
)
from app.pipelines.synthesis import run_area_synthesis, synthesize_area_overview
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

    assert repo.get_user_llm_settings("   ") == {"models": {}, "prompts": {}}
    loaded_1 = repo.get_user_llm_settings("user-1")
    loaded_2 = repo.get_user_llm_settings("user-1")
    assert select_calls == 1  # cached
    assert loaded_1 == loaded_2
    assert loaded_1 == {
        "models": {"synthesis": "gemini-3.1-pro-preview"},
        "prompts": {"area_chat_system": "Concise mode."},
    }

    # Missing table / exception falls back safely
    err_sb = MagicMock()
    err_sb.table.side_effect = RuntimeError("table missing")
    err_repo = SkimRepository(_make_settings(), client=err_sb)
    assert err_repo.get_user_llm_settings("user-x") == {"models": {}, "prompts": {}}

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
