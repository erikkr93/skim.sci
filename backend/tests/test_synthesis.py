"""Unit tests for area-wide synthesis pipeline, Gemini prompts, repo helpers, and CLI."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock, patch

from app.cli import _build_parser, main
from app.db import SkimRepository
from app.gemini_client import GeminiClient
from app.models import (
    AreaSynthesisAnswerOutput,
    AreaSynthesisBatchOutput,
    BackfillAnswersOutput,
    DeepAnalysisOutput,
    FindingsStructured,
    FullTextResult,
    PaperQuestionAnswerOutput,
)
from app.pipelines.synthesis import run_area_synthesis, synthesize_area_overview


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


def test_synthesize_area_overview_skips_when_empty() -> None:
    repo = _FakeSynthesisRepo()
    gemini = MagicMock()
    area = {"id": "area-empty", "name": "Empty Area", "description": "None yet."}

    res_no_q = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(),
    )
    assert res_no_q["status"] == "skipped"
    assert res_no_q["reason"] == "no_synthesis_questions"
    gemini.synthesize_area.assert_not_called()

    repo.synthesis_questions["area-empty"] = [
        {"id": "sq-1", "question_text": "What changed?", "is_active": True}
    ]
    res_no_papers = synthesize_area_overview(
        area,
        repo,  # type: ignore[arg-type]
        gemini,
        _make_settings(),
    )
    assert res_no_papers["status"] == "skipped"
    assert res_no_papers["reason"] == "no_included_papers"
    gemini.synthesize_area.assert_not_called()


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

    # 3. synthesize_area explicitly marks [PRIORITY 1 - SEED] as primary source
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
    assert "[PRIORITY 1 - SEED]" in synth_call["config"].system_instruction
    assert "primary source" in synth_call["config"].system_instruction.lower()
    assert "[PRIORITY 1 - SEED]" in synth_call["contents"]
    assert "[PRIORITY 2]" in synth_call["contents"]
    assert "seed-1" in synth_call["contents"]
    assert "p2-1" in synth_call["contents"]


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


def test_cli_synthesize_subcommand_and_exit_code(capsys: Any) -> None:
    parser = _build_parser()
    parsed = parser.parse_args(["synthesize", "--area-id", "area-42"])
    assert parsed.command == "synthesize"
    assert parsed.area_id == "area-42"

    fake_runtime = (_make_settings(), MagicMock(), MagicMock(), MagicMock())
    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch(
            "app.pipelines.synthesis.run_area_synthesis",
            return_value=[{"area_id": "area-42", "status": "completed", "answers_saved": 2}],
        ),
    ):
        rc = main(["synthesize", "--area-id", "area-42"])
    assert rc == 0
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
