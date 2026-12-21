"""Unit tests for Phase 3: full-text cascade, providers, deep analysis pipeline, and CLI."""

from __future__ import annotations

from types import SimpleNamespace
from typing import Any
from unittest.mock import patch

import httpx

from app.cli import _build_parser
from app.fulltext.base import MAX_PDF_BYTES, FullTextProvider
from app.fulltext.cascade import FullTextCascade, build_default_cascade
from app.fulltext.providers import (
    ArxivSourceProvider,
    BibsamInstitutionalProvider,
    EuropePmcXmlProvider,
    OpenAccessPdfProvider,
    StorageUploadProvider,
    parse_jats_xml_to_markdown,
)
from app.models import (
    BackfillAnswersOutput,
    DeepAnalysisOutput,
    FindingsStructured,
    FullTextResult,
    PaperQuestionAnswerOutput,
    PaperRelationOutput,
    QuestionMutation,
)
from app.pipelines.analysis import (
    analyze_included_work,
    backfill_missing_extraction_answers,
    run_pending_analyses,
)


def _make_settings(**overrides: Any) -> Any:
    defaults = {
        "supabase_url": "https://example.supabase.co",
        "supabase_service_role_key": "test-service-key",
        "gemini_api_key": "test-gemini-key",
        "gemini_triage_model": "gemini-2.5-flash",
        "gemini_analysis_model": "gemini-2.5-flash",
        "gemini_embedding_model": "gemini-embedding-001",
        "embedding_dimensions": 768,
        "unpaywall_email": "test@example.org",
        "backend_api_secret": "top-secret",
        "bibsam_enabled": False,
        "bibsam_proxy_url": None,
    }
    defaults.update(overrides)
    return SimpleNamespace(**defaults)


def _make_analysis_output(
    *,
    relations: list[PaperRelationOutput] | None = None,
    mutations: list[QuestionMutation] | None = None,
    question_answers: list[PaperQuestionAnswerOutput] | None = None,
) -> DeepAnalysisOutput:
    return DeepAnalysisOutput(
        main_findings_summary="The method improves single-cell trajectory accuracy by 18%.",
        findings_structured=FindingsStructured(
            core_claim="Contrastive alignment stabilizes pseudo-time estimation.",
            methodology="Benchmark across three scRNA-seq cohorts with ablation.",
            key_results=["+18% Spearman correlation", "Lower batch sensitivity"],
            limitations=["Limited to RNA velocity-ready datasets"],
            evidence_strength="strong",
            grounding_quotes=["We observe an 18% gain on the pancreas cohort."],
        ),
        frontier_movement_summary="Advances robustness over earlier graph-diffusion baselines.",
        methods_tags=["contrastive-learning", "trajectory-inference"],
        datasets_tags=["pancreas-scrna"],
        novelty_score=0.82,
        relations=relations or [],
        question_mutations=mutations or [],
        question_answers=question_answers or [],
    )


class FakeRepo:
    def __init__(self, *, storage_files: dict[str, bytes] | None = None) -> None:
        self.storage_files: dict[str, bytes] = dict(storage_files or {})
        self.uploaded: list[tuple[str, bytes, str]] = []
        self.work_fulltext_updates: list[tuple[str, str, str | None]] = []
        self.analysis_upserts: list[tuple[str, str, dict[str, Any]]] = []
        self.saved_relations: list[tuple[str, str, list[PaperRelationOutput]]] = []
        self.mutation_calls: list[tuple[str, str, list[QuestionMutation], Any]] = []
        self.prior_papers: list[dict[str, Any]] = []
        self.questions: list[dict[str, Any]] = []
        self.extraction_questions: list[dict[str, Any]] = []
        self.saved_question_answers: list[tuple[str, str, list[PaperQuestionAnswerOutput]]] = []
        self.missing_extraction_items: list[dict[str, Any]] = []
        self.pending_items: list[dict[str, Any]] = []
        self.areas: dict[str, dict[str, Any]] = {}
        self.works: dict[str, dict[str, Any]] = {}

    def download_fulltext(self, storage_path: str) -> bytes:
        if storage_path not in self.storage_files:
            raise FileNotFoundError(storage_path)
        return self.storage_files[storage_path]

    def upload_fulltext(self, storage_path: str, content: bytes, content_type: str) -> str:
        self.uploaded.append((storage_path, content, content_type))
        self.storage_files[storage_path] = content
        return storage_path

    def update_work_fulltext(
        self,
        work_id: str,
        fulltext_source: str,
        storage_path: str | None,
    ) -> None:
        self.work_fulltext_updates.append((work_id, fulltext_source, storage_path))

    def upsert_paper_analysis(
        self,
        area_id: str,
        work_id: str,
        payload: dict[str, Any],
    ) -> dict[str, Any]:
        self.analysis_upserts.append((area_id, work_id, dict(payload)))
        return {"area_id": area_id, "work_id": work_id, **payload}

    def match_area_included_works(
        self,
        area_id: str,
        query_embedding: list[float],
        exclude_work_id: str | None = None,
        match_count: int = 8,
    ) -> list[dict[str, Any]]:
        return list(self.prior_papers)[:match_count]

    def save_paper_relations(
        self,
        area_id: str,
        source_work_id: str,
        relations: list[PaperRelationOutput],
    ) -> list[dict[str, Any]]:
        self.saved_relations.append((area_id, source_work_id, list(relations)))
        return [rel.model_dump() for rel in relations]

    def list_area_questions(self, area_id: str) -> list[dict[str, Any]]:
        return list(self.questions)

    def list_area_extraction_questions(
        self,
        area_id: str,
        active_only: bool = True,
    ) -> list[dict[str, Any]]:
        if active_only:
            return [q for q in self.extraction_questions if q.get("is_active", True)]
        return list(self.extraction_questions)

    def upsert_paper_question_answers(
        self,
        area_id: str,
        work_id: str,
        answers: list[PaperQuestionAnswerOutput],
    ) -> list[dict[str, Any]]:
        self.saved_question_answers.append((area_id, work_id, list(answers)))
        return [a.model_dump() for a in answers]

    def list_active_areas(self, area_id: str | None = None) -> list[dict[str, Any]]:
        if area_id is not None:
            area = self.areas.get(area_id)
            return [area] if area else []
        return list(self.areas.values())

    def list_papers_missing_extraction_answers(
        self,
        area_id: str,
        limit: int = 20,
    ) -> list[dict[str, Any]]:
        return [
            item for item in self.missing_extraction_items if item.get("area_id") == area_id
        ][:limit]

    def apply_question_mutations(
        self,
        area_id: str,
        work_id: str,
        mutations: list[QuestionMutation],
        embed_fn: Any = None,
    ) -> list[dict[str, Any]]:
        self.mutation_calls.append((area_id, work_id, list(mutations), embed_fn))
        return [{"action": m.action, "question_text": m.question_text} for m in mutations]

    def list_included_pending_analysis(
        self,
        area_id: str | None = None,
        limit: int = 20,
        force_work_id: str | None = None,
    ) -> list[dict[str, Any]]:
        return list(self.pending_items)[:limit]

    def get_area(self, area_id: str) -> dict[str, Any] | None:
        return self.areas.get(area_id)

    def get_work(self, work_id: str) -> dict[str, Any] | None:
        return self.works.get(work_id)


class FakeGemini:
    def __init__(
        self,
        *,
        analysis: DeepAnalysisOutput | None = None,
        raise_on_analyze: Exception | None = None,
        backfill_output: BackfillAnswersOutput | None = None,
        raise_on_backfill_work_ids: set[str] | None = None,
    ) -> None:
        self.analysis = analysis or _make_analysis_output()
        self.raise_on_analyze = raise_on_analyze
        self.backfill_output = backfill_output or BackfillAnswersOutput()
        self.raise_on_backfill_work_ids = raise_on_backfill_work_ids or set()
        self.embedded_texts: list[str] = []
        self.analyze_calls: list[dict[str, Any]] = []
        self.backfill_calls: list[dict[str, Any]] = []

    def embed_text(self, text: str) -> list[float]:
        self.embedded_texts.append(text)
        return [0.1, 0.2, 0.3]

    def analyze_paper(
        self,
        area_name: str,
        area_description: str,
        work: dict[str, Any],
        fulltext: FullTextResult,
        prior_papers: list[dict[str, Any]],
        active_questions: list[dict[str, Any]],
        extraction_questions: list[dict[str, Any]] | None = None,
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> DeepAnalysisOutput:
        self.analyze_calls.append(
            {
                "area_name": area_name,
                "area_description": area_description,
                "work": work,
                "fulltext": fulltext,
                "prior_papers": prior_papers,
                "active_questions": active_questions,
                "extraction_questions": extraction_questions,
                "model": model,
                "prompts": prompts,
            }
        )
        if self.raise_on_analyze is not None:
            raise self.raise_on_analyze
        return self.analysis

    def backfill_extraction_answers(
        self,
        area_name: str,
        area_description: str,
        work: dict[str, Any],
        fulltext: FullTextResult,
        missing_questions: list[dict[str, Any]],
        analysis_summary: str | None = None,
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> BackfillAnswersOutput:
        self.backfill_calls.append(
            {
                "area_name": area_name,
                "area_description": area_description,
                "work": work,
                "fulltext": fulltext,
                "missing_questions": missing_questions,
                "analysis_summary": analysis_summary,
                "model": model,
                "prompts": prompts,
            }
        )
        if str(work.get("id")) in self.raise_on_backfill_work_ids:
            raise RuntimeError(f"Backfill error for {work.get('id')}")
        return self.backfill_output


class StubProvider(FullTextProvider):
    def __init__(
        self,
        name: str,
        result: FullTextResult | None = None,
        error: Exception | None = None,
        calls: list[str] | None = None,
    ) -> None:
        self.name = name
        self._result = result
        self._error = error
        self._calls = calls if calls is not None else []

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        self._calls.append(self.name)
        if self._error is not None:
            raise self._error
        return self._result


def test_default_cascade_priority_order() -> None:
    cascade = build_default_cascade(_make_settings())
    assert [p.name for p in cascade.providers] == [
        "storage_upload",
        "epmc_xml",
        "arxiv_src",
        "biorxiv_api",
        "oa_pdf",
        "bibsam_institutional",
    ]


def test_cascade_stops_at_first_hit_and_survives_errors() -> None:
    calls: list[str] = []
    repo = FakeRepo()
    cascade = FullTextCascade(
        [
            StubProvider("first_miss", result=None, calls=calls),
            StubProvider("broken", error=RuntimeError("boom"), calls=calls),
            StubProvider(
                "epmc_xml",
                result=FullTextResult(source="epmc_xml", text="# Paper\n\nBody text."),
                calls=calls,
            ),
            StubProvider(
                "should_not_run",
                result=FullTextResult(source="oa_pdf", pdf_bytes=b"%PDF-1.7"),
                calls=calls,
            ),
        ]
    )

    result = cascade.fetch({"id": "work-1"}, repo)

    assert calls == ["first_miss", "broken", "epmc_xml"]
    assert result.source == "epmc_xml"
    assert result.storage_path == "works/work-1/fulltext.md"
    assert repo.uploaded == [
        ("works/work-1/fulltext.md", b"# Paper\n\nBody text.", "text/markdown; charset=utf-8")
    ]
    assert repo.work_fulltext_updates == [("work-1", "epmc_xml", "works/work-1/fulltext.md")]


def test_cascade_does_not_reupload_storage_hit() -> None:
    repo = FakeRepo(storage_files={"works/w-2/fulltext.md": b"# Stored Markdown"})
    provider = StorageUploadProvider()
    cascade = FullTextCascade([provider])

    result = cascade.fetch(
        {
            "id": "w-2",
            "fulltext_source": "manual_upload",
            "fulltext_storage_path": "works/w-2/fulltext.md",
        },
        repo,
    )

    assert result.source == "manual_upload"
    assert result.text == "# Stored Markdown"
    assert result.storage_path == "works/w-2/fulltext.md"
    assert repo.uploaded == []
    assert repo.work_fulltext_updates == []


def test_cascade_caches_pdf_bytes_and_falls_back_to_none() -> None:
    repo = FakeRepo()
    pdf_bytes = b"%PDF-1.4\nfake-pdf"
    cascade = FullTextCascade(
        [StubProvider("arxiv_src", result=FullTextResult(source="arxiv_src", pdf_bytes=pdf_bytes))]
    )
    result = cascade.fetch({"id": "w-3"}, repo)
    assert result.storage_path == "works/w-3/paper.pdf"
    assert repo.uploaded[0] == ("works/w-3/paper.pdf", pdf_bytes, "application/pdf")

    empty_cascade = FullTextCascade([StubProvider("miss", result=None)])
    assert empty_cascade.fetch({"id": "w-4"}, repo) == FullTextResult(source="none")


def test_bibsam_provider_hook_returns_none() -> None:
    work = {"id": "w-1", "doi": "10.1000/test"}
    assert BibsamInstitutionalProvider(enabled=False, proxy_url=None).fetch(work, None) is None
    assert (
        BibsamInstitutionalProvider(enabled=True, proxy_url=None).fetch(work, None) is None
    )
    assert (
        BibsamInstitutionalProvider(enabled=True, proxy_url="https://bibsam.example.se").fetch(
            work, None
        )
        is None
    )


def test_parse_jats_xml_to_markdown_extracts_sections_and_skips_boilerplate() -> None:
    sample_xml = """
    <article xmlns="https://jats.nlm.nih.gov">
      <front>
        <article-meta>
          <title-group>
            <article-title>Single-Cell Frontier Mapping</article-title>
          </title-group>
          <abstract>
            <p>We present a robust method for lineage tracking.</p>
          </abstract>
        </article-meta>
      </front>
      <body>
        <sec>
          <title>Introduction</title>
          <p>Prior studies showed promise<xref ref-type="bibr">1,2</xref> in mouse models.</p>
          <sec>
            <title>Motivation</title>
            <p>Batch effects remain a major obstacle.</p>
          </sec>
        </sec>
        <sec sec-type="funding">
          <title>Funding</title>
          <p>Supported by grant 12345.</p>
        </sec>
        <sec>
          <title>References</title>
          <p>1. Old paper.</p>
        </sec>
        <list>
          <list-item><p>First takeaway.</p></list-item>
        </list>
      </body>
      <back>
        <ref-list>
          <ref id="r1"><mixed-citation>Should be skipped.</mixed-citation></ref>
        </ref-list>
        <ack><p>Thanks to everyone.</p></ack>
      </back>
    </article>
    """
    md = parse_jats_xml_to_markdown(sample_xml)

    assert "# Single-Cell Frontier Mapping" in md
    assert "## Abstract" in md
    assert "We present a robust method for lineage tracking." in md
    assert "## Introduction" in md
    assert "Prior studies showed promise in mouse models." in md
    assert "### Motivation" in md
    assert "- First takeaway." in md
    assert "grant 12345" not in md
    assert "Old paper" not in md
    assert "Should be skipped" not in md
    assert "Thanks to everyone" not in md


def test_epmc_provider_resolves_pmcid_via_search() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/search"):
            return httpx.Response(
                200,
                json={"resultList": {"result": [{"pmcid": "PMC123456"}]}},
            )
        if request.url.path.endswith("/PMC123456/fullTextXML"):
            return httpx.Response(
                200,
                text=(
                    "<article><front><article-meta><title-group>"
                    "<article-title>Test EPMC</article-title></title-group></article-meta></front>"
                    "<body><sec><title>Results</title><p>Strong signal observed.</p></sec></body>"
                    "</article>"
                ),
            )
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = EuropePmcXmlProvider(client=client)
        result = provider.fetch({"id": "w-epmc", "pmid": "99999"}, FakeRepo())

    assert result is not None
    assert result.source == "epmc_xml"
    assert result.text is not None
    assert "## Results" in result.text
    assert "Strong signal observed." in result.text


def test_arxiv_provider_validates_pdf_and_size_cap() -> None:
    pdf_payload = b"%PDF-1.7\n%binary"

    def ok_handler(request: httpx.Request) -> httpx.Response:
        assert str(request.url) == "https://arxiv.org/pdf/2501.12345.pdf"
        return httpx.Response(200, content=pdf_payload)

    with (
        httpx.Client(transport=httpx.MockTransport(ok_handler)) as client,
        patch("app.fulltext.providers.extract_pdf_markdown", return_value=None),
    ):
        result = ArxivSourceProvider(client=client).fetch(
            {"id": "w-ax", "arxiv_id": "arXiv:2501.12345"},
            FakeRepo(),
        )
    assert result is not None
    assert result.source == "arxiv_src"
    assert result.pdf_bytes == pdf_payload
    assert result.text is None

    def html_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, content=b"<html>not a pdf</html>")

    with httpx.Client(transport=httpx.MockTransport(html_handler)) as client:
        assert (
            ArxivSourceProvider(client=client).fetch({"id": "w-ax", "arxiv_id": "2501.1"}, None)
            is None
        )

    def oversized_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            headers={"content-length": str(MAX_PDF_BYTES + 1)},
            content=pdf_payload,
        )

    with httpx.Client(transport=httpx.MockTransport(oversized_handler)) as client:
        assert (
            ArxivSourceProvider(client=client).fetch({"id": "w-ax", "arxiv_id": "2501.2"}, None)
            is None
        )


def test_oa_pdf_provider_uses_unpaywall_fallback() -> None:
    pdf_payload = b"%PDF-1.5\nopen-access"

    def handler(request: httpx.Request) -> httpx.Response:
        if "api.unpaywall.org" in str(request.url):
            assert request.url.params.get("email") == "test@example.org"
            return httpx.Response(
                200,
                json={"best_oa_location": {"url_for_pdf": "https://oa.example.org/paper.pdf"}},
            )
        if str(request.url) == "https://oa.example.org/paper.pdf":
            return httpx.Response(200, content=pdf_payload)
        return httpx.Response(404)

    with (
        httpx.Client(transport=httpx.MockTransport(handler)) as client,
        patch("app.fulltext.providers.extract_pdf_markdown", return_value="# Extracted OA"),
    ):
        result = OpenAccessPdfProvider(
            unpaywall_email="test@example.org",
            client=client,
        ).fetch({"id": "w-oa", "doi": "10.1000/oa"}, FakeRepo())

    assert result is not None
    assert result.source == "oa_pdf"
    assert result.text == "# Extracted OA"
    assert result.pdf_bytes == pdf_payload


def test_analyze_included_work_filters_relations_and_forwards_mutations() -> None:
    repo = FakeRepo()
    repo.prior_papers = [
        {"work_id": "prior-1", "title": "Prior Paper 1"},
        {"id": "prior-2", "title": "Prior Paper 2"},
    ]
    repo.questions = [{"id": "q-1", "question_text": "How to stabilize pseudotime?"}]

    relations = [
        PaperRelationOutput(
            target_work_id="prior-1",
            relation_type="extends",
            similarity_score=0.9,
            explanation="Builds directly on contrastive loss.",
        ),
        PaperRelationOutput(
            target_work_id="prior-1",
            relation_type="extends",
            similarity_score=0.88,
            explanation="Duplicate edge should be dropped.",
        ),
        PaperRelationOutput(
            target_work_id="hallucinated-id",
            relation_type="related",
            similarity_score=0.4,
            explanation="Should be filtered out.",
        ),
        PaperRelationOutput(
            target_work_id="work-cur",
            relation_type="supersedes",
            similarity_score=1.0,
            explanation="Self reference should be dropped.",
        ),
    ]
    mutations = [
        QuestionMutation(
            action="add_evidence",
            question_id="q-1",
            question_text="How to stabilize pseudotime?",
            summary="Provides benchmark evidence across three cohorts.",
        )
    ]
    gemini = FakeGemini(analysis=_make_analysis_output(relations=relations, mutations=mutations))
    cascade = FullTextCascade(
        [StubProvider("epmc_xml", result=FullTextResult(source="epmc_xml", text="# Full paper"))]
    )
    settings = _make_settings()
    area = {"id": "area-1", "name": "Single-cell AI", "description": "ML for scRNA-seq"}
    work = {
        "id": "work-cur",
        "title": "New Trajectory Model",
        "abstract": "Abstract text.",
        "embedding": "[0.5, 0.25, 0.1]",
    }

    result = analyze_included_work(area, work, repo, gemini, cascade, settings)

    assert result["status"] == "completed"
    assert result["analysis_depth"] == "full_text"
    assert result["relations_saved"] == 1
    assert result["question_mutations_applied"] == 0
    assert gemini.embedded_texts == []  # Reused string-encoded pgvector embedding
    assert gemini.analyze_calls[0]["active_questions"] == []

    assert repo.analysis_upserts[0][2]["status"] == "processing"
    completed_payload = repo.analysis_upserts[1][2]
    assert completed_payload["status"] == "completed"
    assert completed_payload["analysis_depth"] == "full_text"
    assert completed_payload["model_used"] == "gemini-2.5-flash"

    assert len(repo.saved_relations) == 1
    saved_edges = repo.saved_relations[0][2]
    assert len(saved_edges) == 1
    assert saved_edges[0].target_work_id == "prior-1"

    assert repo.mutation_calls == []


def test_analyze_included_work_applies_user_llm_settings() -> None:
    repo = FakeRepo()
    repo.get_user_llm_settings = lambda uid: {  # type: ignore[attr-defined]
        "models": {"analysis": "gemini-3.1-pro-preview"},
        "prompts": {"analyze_paper_system": "Custom analyst."},
    }
    gemini = FakeGemini()
    cascade = FullTextCascade(
        [StubProvider("epmc_xml", result=FullTextResult(source="epmc_xml", text="# Paper"))]
    )
    area = {
        "id": "area-1",
        "user_id": "user-1",
        "name": "Single-cell AI",
        "description": "ML for scRNA-seq",
    }
    work = {"id": "w-1", "title": "Paper", "abstract": "Abs", "embedding": [0.1, 0.2]}

    result = analyze_included_work(area, work, repo, gemini, cascade, _make_settings())

    assert result["status"] == "completed"
    assert repo.analysis_upserts[-1][2]["model_used"] == "gemini-3.1-pro-preview"
    assert gemini.analyze_calls[0]["model"] == "gemini-3.1-pro-preview"
    assert gemini.analyze_calls[0]["prompts"] == {"analyze_paper_system": "Custom analyst."}


def test_analyze_included_work_abstract_fallback_and_pdf_depth() -> None:
    repo = FakeRepo()
    gemini = FakeGemini()
    settings = _make_settings()
    area = {"id": "area-1", "name": "AI", "description": "desc"}
    work = {"id": "work-abs", "title": "Abstract Only Paper", "abstract": "Just an abstract."}

    res_abs = analyze_included_work(
        area,
        work,
        repo,
        gemini,
        FullTextCascade([StubProvider("miss", result=None)]),
        settings,
    )
    assert res_abs["status"] == "completed"
    assert res_abs["analysis_depth"] == "abstract_only"
    assert gemini.embedded_texts == ["Abstract Only Paper\n\nJust an abstract."]

    res_pdf = analyze_included_work(
        area,
        work,
        repo,
        gemini,
        FullTextCascade(
            [StubProvider("oa_pdf", result=FullTextResult(source="oa_pdf", pdf_bytes=b"%PDF-1.7"))]
        ),
        settings,
    )
    assert res_pdf["status"] == "completed"
    assert res_pdf["analysis_depth"] == "full_text"


def test_analyze_included_work_records_failure() -> None:
    repo = FakeRepo()
    gemini = FakeGemini(raise_on_analyze=RuntimeError("Gemini timeout"))
    cascade = FullTextCascade([StubProvider("miss", result=None)])
    area = {"id": "area-1", "name": "AI", "description": "desc"}
    work = {"id": "work-err", "title": "Broken Paper", "abstract": "Oops.", "embedding": [0.1, 0.2]}

    result = analyze_included_work(area, work, repo, gemini, cascade, _make_settings())

    assert result["status"] == "failed"
    assert "Gemini timeout" in result["error_message"]
    assert repo.analysis_upserts[-1][2]["status"] == "failed"
    assert "Gemini timeout" in repo.analysis_upserts[-1][2]["error_message"]


def test_run_pending_analyses_handles_missing_records() -> None:
    repo = FakeRepo()
    repo.pending_items = [
        {"area_id": "missing-area", "work_id": "missing-work"},
        {
            "area_id": "area-1",
            "work_id": "work-1",
            "area": {"id": "area-1", "name": "Bio", "description": "Biology"},
            "work": {"id": "work-1", "title": "Cell Study", "abstract": "Findings."},
        },
    ]
    results = run_pending_analyses(
        repo,
        FakeGemini(),
        FullTextCascade([]),
        _make_settings(),
        limit=10,
    )

    assert len(results) == 2
    assert results[0]["status"] == "failed"
    assert results[1]["status"] == "completed"


def test_cli_parser_subcommands() -> None:
    parser = _build_parser()
    scan_args = parser.parse_args(["scan", "--area-id", "a1", "--lookback-days", "14"])
    assert scan_args.command == "scan"
    assert scan_args.area_id == "a1"
    assert scan_args.lookback_days == 14

    analyze_args = parser.parse_args(["analyze", "--work-id", "w1", "--limit", "5"])
    assert analyze_args.command == "analyze"
    assert analyze_args.work_id == "w1"
    assert analyze_args.limit == 5

    daily_args = parser.parse_args(["run-daily", "--limit", "10"])
    assert daily_args.command == "run-daily"
    assert daily_args.limit == 10

    synth_args = parser.parse_args(["synthesize", "--area-id", "a1"])
    assert synth_args.command == "synthesize"
    assert synth_args.area_id == "a1"


def test_analyze_included_work_filters_and_persists_extraction_answers() -> None:
    repo = FakeRepo()
    repo.extraction_questions = [
        {"id": "eq-1", "label": "Methods", "question_text": "What methods are used?"},
        {"id": "eq-2", "label": "Data", "question_text": "What data are used?"},
        {
            "id": "eq-inactive",
            "label": "Old",
            "question_text": "Inactive question?",
            "is_active": False,
        },
    ]
    answers = [
        PaperQuestionAnswerOutput(
            question_id="eq-1",
            answer_text="Uses contrastive graph alignment.",
            confidence="high",
            evidence_quote="We train a contrastive graph encoder.",
        ),
        PaperQuestionAnswerOutput(
            question_id="eq-2",
            answer_text="   ",  # empty text must be dropped
            confidence="not_stated",
        ),
        PaperQuestionAnswerOutput(
            question_id="eq-inactive",  # inactive question must be dropped
            answer_text="Should not save.",
            confidence="medium",
        ),
        PaperQuestionAnswerOutput(
            question_id="hallucinated-q",  # unknown question must be dropped
            answer_text="Should not save.",
            confidence="medium",
        ),
    ]
    gemini = FakeGemini(analysis=_make_analysis_output(question_answers=answers))
    cascade = FullTextCascade(
        [StubProvider("epmc_xml", result=FullTextResult(source="epmc_xml", text="# Full paper"))]
    )
    area = {"id": "area-1", "name": "Single-cell AI", "description": "ML for scRNA-seq"}
    work = {"id": "w-1", "title": "Paper", "abstract": "Abstract.", "embedding": [0.1, 0.2]}

    result = analyze_included_work(area, work, repo, gemini, cascade, _make_settings())

    assert result["status"] == "completed"
    assert result["question_answers_saved"] == 1
    assert len(gemini.analyze_calls[0]["extraction_questions"]) == 2
    assert len(repo.saved_question_answers) == 1
    saved_area, saved_work, saved_list = repo.saved_question_answers[0]
    assert saved_area == "area-1"
    assert saved_work == "w-1"
    assert [a.question_id for a in saved_list] == ["eq-1"]


def test_backfill_missing_extraction_answers_filters_and_isolates_errors() -> None:
    repo = FakeRepo()
    repo.areas = {"area-1": {"id": "area-1", "name": "Bio", "description": "Biology"}}
    repo.missing_extraction_items = [
        {
            "area_id": "area-1",
            "work_id": "w-ok",
            "area": repo.areas["area-1"],
            "work": {"id": "w-ok", "title": "Good Paper", "abstract": "Findings."},
            "missing_questions": [
                {"id": "eq-new", "label": "Datasets", "question_text": "Which datasets?"}
            ],
            "analysis_summary": "Prior summary text.",
        },
        {
            "area_id": "area-1",
            "work_id": "w-fail",
            "area": repo.areas["area-1"],
            "work": {"id": "w-fail", "title": "Bad Paper", "abstract": "Oops."},
            "missing_questions": [
                {"id": "eq-new", "label": "Datasets", "question_text": "Which datasets?"}
            ],
            "analysis_summary": None,
        },
        {
            "area_id": "area-1",
            "work_id": "w-over-limit",
            "area": repo.areas["area-1"],
            "work": {"id": "w-over-limit", "title": "Third Paper"},
            "missing_questions": [
                {"id": "eq-new", "label": "Datasets", "question_text": "Which datasets?"}
            ],
        },
    ]
    gemini = FakeGemini(
        backfill_output=BackfillAnswersOutput(
            question_answers=[
                PaperQuestionAnswerOutput(
                    question_id="eq-new",
                    answer_text="Evaluated on PBMC 68k.",
                    confidence="high",
                    evidence_quote="We evaluate on PBMC 68k.",
                ),
                PaperQuestionAnswerOutput(
                    question_id="invalid-eq",
                    answer_text="Should be filtered out.",
                    confidence="medium",
                ),
            ]
        ),
        raise_on_backfill_work_ids={"w-fail"},
    )
    cascade = FullTextCascade(
        [StubProvider("epmc_xml", result=FullTextResult(source="epmc_xml", text="Full text"))]
    )

    results = backfill_missing_extraction_answers(
        repo,
        gemini,
        cascade,
        _make_settings(),
        area_id="area-1",
        limit=2,
    )

    assert len(results) == 2
    assert results[0]["status"] == "completed"
    assert results[0]["answers_saved"] == 1
    assert results[0]["missing_count"] == 1
    assert results[1]["status"] == "failed"
    assert "Backfill error" in results[1]["error_message"]

    assert gemini.backfill_calls[0]["analysis_summary"] == "Prior summary text."
    assert len(repo.saved_question_answers) == 1
    assert [a.question_id for a in repo.saved_question_answers[0][2]] == ["eq-new"]


def test_analysis_model_override_precedence_and_cli_flags() -> None:
    repo = FakeRepo()
    repo.areas = {
        "area-1": {
            "id": "area-1",
            "user_id": "u-1",
            "name": "Bio",
            "description": "Biology",
        }
    }
    repo.get_user_llm_settings = lambda _uid: {  # type: ignore[attr-defined]
        "models": {"analysis": "gemini-3.5-flash"},
        "prompts": {},
    }
    work = {"id": "w-1", "title": "Seed Paper", "abstract": "Findings.", "embedding": [0.1, 0.2]}
    repo.pending_items = [
        {"area_id": "area-1", "work_id": "w-1", "area": repo.areas["area-1"], "work": work}
    ]
    repo.missing_extraction_items = [
        {
            "area_id": "area-1",
            "work_id": "w-1",
            "area": repo.areas["area-1"],
            "work": work,
            "missing_questions": [{"id": "eq-1", "label": "Methods", "question_text": "Methods?"}],
        }
    ]
    gemini = FakeGemini(
        backfill_output=BackfillAnswersOutput(
            question_answers=[
                PaperQuestionAnswerOutput(
                    question_id="eq-1",
                    answer_text="Diffusion model.",
                    confidence="high",
                )
            ]
        )
    )
    cascade = FullTextCascade([StubProvider("miss", result=None)])
    settings = _make_settings(gemini_analysis_model="gemini-3.5-flash-lite")

    results = run_pending_analyses(
        repo,
        gemini,
        cascade,
        settings,
        area_id="area-1",
        model_override="gemini-4-carbon",
    )
    assert results[0]["status"] == "completed"
    assert gemini.analyze_calls[0]["model"] == "gemini-4-carbon"
    assert repo.analysis_upserts[-1][2]["model_used"] == "gemini-4-carbon"

    backfill_results = backfill_missing_extraction_answers(
        repo,
        gemini,
        cascade,
        settings,
        area_id="area-1",
        model_override="gemini-4-neon",
    )
    assert backfill_results[0]["status"] == "completed"
    assert gemini.backfill_calls[0]["model"] == "gemini-4-neon"

    parser = _build_parser()
    parsed_analyze = parser.parse_args(["analyze", "--work-id", "w-1", "--model", "gemini-4-carbon"])
    assert parsed_analyze.command == "analyze"
    assert parsed_analyze.work_id == "w-1"
    assert parsed_analyze.model == "gemini-4-carbon"

    parsed_daily = parser.parse_args(["run-daily", "--model", "gemini-4-neon"])
    assert parsed_daily.command == "run-daily"
    assert parsed_daily.model == "gemini-4-neon"
