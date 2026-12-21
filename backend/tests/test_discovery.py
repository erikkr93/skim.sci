import json
import math
from datetime import date, timedelta
from typing import Any
from unittest.mock import AsyncMock, MagicMock, patch

import httpx
import pytest

from app.cli import _build_parser, main
from app.config import Settings
from app.db import SkimRepository, parse_vector
from app.models import (
    AreaQueryPlan,
    AreaRefinementOutput,
    Author,
    NormalizedWork,
    TriageCardOutput,
)
from app.pipelines.discovery import (
    AUTO_DECLINE_EXCLUDE_REASON,
    _compute_feedback_fingerprint,
    _score_candidate,
    compute_preference_embedding,
    generate_area_refinement_suggestion,
    run_all_areas_discovery,
    run_area_discovery,
)
from app.sources.dedup import (
    compute_title_fingerprint,
    deduplicate_works,
    normalize_arxiv_id,
    normalize_doi,
    normalize_openalex_id,
    normalize_pmid,
)
from app.sources.openalex import OpenAlexClient, normalize_openalex_work, reconstruct_abstract
from app.sources.preprints import (
    ArxivClient,
    EuropePMCClient,
    normalize_biorxiv_item,
    normalize_epmc_item,
    parse_arxiv_feed,
)
from app.sources.semantic_scholar import normalize_s2_paper, to_s2_identifier


def _make_settings(**overrides: Any) -> Settings:
    defaults: dict[str, Any] = {
        "supabase_url": "https://example.supabase.co",
        "supabase_service_role_key": "test-service-role-key",
        "gemini_api_key": "test-gemini-key",
        "daily_triage_limit_per_area": 5,
        "lookback_days_default": 7,
    }
    defaults.update(overrides)
    return Settings(**defaults)


def test_identifier_normalization() -> None:
    assert (
        normalize_doi("https://doi.org/10.1038/S41586-024-00001-1.")
        == "10.1038/s41586-024-00001-1"
    )
    assert normalize_doi("doi: 10.1101/2025.01.01.123456") == "10.1101/2025.01.01.123456"
    assert normalize_doi("not-a-doi") is None

    assert normalize_arxiv_id("https://arxiv.org/abs/2501.01234v2") == "2501.01234"
    assert normalize_arxiv_id("arXiv:2501.01234v1.pdf") == "2501.01234"
    assert normalize_arxiv_id("hep-th/9901001v3") == "hep-th/9901001"

    assert normalize_pmid("PMID: 39123456") == "39123456"
    assert normalize_pmid(None) is None

    assert normalize_openalex_id("https://openalex.org/w123456789") == "W123456789"
    assert normalize_openalex_id("W42") == "W42"
    assert normalize_openalex_id("invalid") is None

    assert compute_title_fingerprint("Café-au-lait: A Deep-Learning Study!") == (
        "cafe au lait a deep learning study"
    )


def test_deduplicate_works_transitive_merge() -> None:
    w1 = NormalizedWork(
        title="Protein Diffusion Models",
        doi="https://doi.org/10.1000/ABC",
        openalex_id="W111",
        abstract="Short abstract.",
        authors=[Author(name="Ada Lovelace")],
        discovery_channel="openalex_search",
    )
    w2 = NormalizedWork(
        title="Protein Diffusion Models",
        openalex_id="https://openalex.org/W111",
        arxiv_id="2502.00001v2",
        abstract="A much longer and more informative abstract about protein diffusion models.",
        authors=[
            Author(name="Ada Lovelace", affiliation="Oxford"),
            Author(name="Grace Hopper"),
        ],
        discovery_channel="arxiv_search",
    )
    w3 = NormalizedWork(
        title="Protein Diffusion Models (Preprint)",
        arxiv_id="arXiv:2502.00001v1",
        s2_paper_id="ABCDEF1234",
        discovery_channel="s2_recommendations",
    )
    w4 = NormalizedWork(
        title="Distinct Unrelated Paper",
        doi="10.1000/xyz",
        discovery_channel="europe_pmc_search",
    )

    deduped = deduplicate_works([w1, w2, w3, w4])
    assert len(deduped) == 2

    merged, channels = deduped[0]
    assert merged.doi == "10.1000/abc"
    assert merged.openalex_id == "W111"
    assert merged.arxiv_id == "2502.00001"
    assert merged.s2_paper_id == "abcdef1234"
    assert merged.abstract and "more informative" in merged.abstract
    assert len(merged.authors) == 2
    assert channels == ["arxiv_search", "openalex_search", "s2_recommendations"]

    other, other_channels = deduped[1]
    assert other.doi == "10.1000/xyz"
    assert other_channels == ["europe_pmc_search"]


def test_openalex_abstract_reconstruction_and_normalization() -> None:
    inverted = {
        "We": [0],
        "present": [1],
        "a": [2, 5],
        "method": [3],
        "for": [4],
        "model": [6],
        "test.": [8],  # deliberate gap at 7
    }
    assert reconstruct_abstract(inverted) == "We present a method for a model test."
    assert reconstruct_abstract(None) is None
    assert reconstruct_abstract({}) is None

    item = {
        "id": "https://openalex.org/W999888",
        "display_name": "Spatial Transcriptomics at Scale",
        "doi": "https://doi.org/10.1038/s41592-025-0001",
        "ids": {
            "openalex": "https://openalex.org/W999888",
            "doi": "https://doi.org/10.1038/s41592-025-0001",
            "pmid": "https://pubmed.ncbi.nlm.nih.gov/40111222",
        },
        "publication_date": "2026-12-15",
        "abstract_inverted_index": inverted,
        "authorships": [
            {
                "author": {"display_name": "Jane Doe", "orcid": "https://orcid.org/0000-0001"},
                "institutions": [{"display_name": "Karolinska Institutet"}],
            }
        ],
        "primary_location": {"source": {"display_name": "Nature Methods"}},
        "open_access": {"is_oa": True, "oa_status": "gold", "oa_url": "https://example.org/p.pdf"},
        "cited_by_count": 12,
    }
    work = normalize_openalex_work(item)
    assert work is not None
    assert work.openalex_id == "W999888"
    assert work.pmid == "40111222"
    assert work.doi == "10.1038/s41592-025-0001"
    assert work.venue == "Nature Methods"
    assert work.published_at == date(2026, 12, 15)
    assert work.authors[0].affiliation == "Karolinska Institutet"
    assert work.abstract == "We present a method for a model test."


def test_preprints_and_s2_normalization() -> None:
    arxiv_xml = """<?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
      <entry>
        <id>http://arxiv.org/abs/2612.01234v2</id>
        <published>2026-12-16T10:00:00Z</published>
        <title>Neural Operators for\n  Fluid Flow</title>
        <summary>We introduce a fast neural operator.</summary>
        <author><name>Alan Turing</name></author>
        <arxiv:doi>10.1000/arxiv.123</arxiv:doi>
        <arxiv:primary_category term="cs.LG"/>
        <category term="cs.LG"/>
        <link title="pdf" href="https://arxiv.org/pdf/2612.01234v2" type="application/pdf"/>
      </entry>
      <entry>
        <id>http://arxiv.org/abs/2501.00001v1</id>
        <published>2025-01-01T00:00:00Z</published>
        <title>Old Paper</title>
        <summary>Too old.</summary>
      </entry>
    </feed>"""

    arxiv_works = parse_arxiv_feed(arxiv_xml, from_date=date(2026, 12, 1))
    assert len(arxiv_works) == 1
    assert arxiv_works[0].arxiv_id == "2612.01234"
    assert arxiv_works[0].title == "Neural Operators for Fluid Flow"
    assert arxiv_works[0].doi == "10.1000/arxiv.123"

    bio_item = {
        "title": "Single-cell Perturbation Atlas",
        "abstract": "Atlas abstract.",
        "authors": "Smith, A.; Jones, B.",
        "doi": "10.1101/2026.12.14.999999",
        "date": "2026-12-14",
        "category": "bioinformatics",
        "version": "1",
    }
    bio_work = normalize_biorxiv_item(bio_item, server="biorxiv")
    assert bio_work is not None
    assert bio_work.doi == "10.1101/2026.12.14.999999"
    assert len(bio_work.authors) == 2

    epmc_item = {
        "title": "CRISPR Base Editing Screen.",
        "abstractText": "Screen results.",
        "pmid": "40222333",
        "pmcid": "PMC1234567",
        "doi": "10.1016/j.cell.2026.01.001",
        "journalTitle": "Cell",
        "firstPublicationDate": "2026-12-15",
        "isOpenAccess": "Y",
        "inEPMC": "Y",
        "authorList": {"author": [{"fullName": "Linus Pauling", "affiliation": "Caltech"}]},
        "fullTextUrlList": {
            "fullTextUrl": [
                {"documentStyle": "pdf", "availabilityCode": "OA", "url": "https://epmc.org/p.pdf"}
            ]
        },
    }
    epmc_work = normalize_epmc_item(epmc_item)
    assert epmc_work is not None
    assert epmc_work.title == "CRISPR Base Editing Screen"
    assert epmc_work.pmid == "40222333"
    assert epmc_work.metadata["pmcid"] == "PMC1234567"
    assert epmc_work.metadata["has_fulltext_xml"] is True

    s2_item = {
        "paperId": "DEADbeef1234",
        "externalIds": {"DOI": "10.1000/s2", "ArXiv": "2612.55555", "PubMed": "40999999"},
        "title": "Graph Transformers for Chemistry",
        "abstract": "Chemistry abstract.",
        "authors": [{"name": "Marie Curie"}],
        "venue": "NeurIPS",
        "publicationDate": "2026-12-10",
        "openAccessPdf": {"url": "https://s2.example/p.pdf"},
        "citationCount": 7,
    }
    s2_work = normalize_s2_paper(s2_item)
    assert s2_work is not None
    assert s2_work.s2_paper_id == "deadbeef1234"
    assert s2_work.arxiv_id == "2612.55555"
    assert to_s2_identifier({"s2_paper_id": "abc"}) == "abc"
    assert to_s2_identifier({"doi": "10.1000/X"}) == "DOI:10.1000/x"
    assert to_s2_identifier({"arxiv_id": "2501.00001v2"}) == "ARXIV:2501.00001"
    assert to_s2_identifier({"pmid": "12345"}) == "PMID:12345"


def test_parse_vector_and_preference_embedding() -> None:
    assert parse_vector([0.1, 0.2]) == [0.1, 0.2]
    assert parse_vector("[0.5, -0.5, 0.0]") == [0.5, -0.5, 0.0]
    assert parse_vector(None) is None
    assert parse_vector("") is None

    pref = compute_preference_embedding(
        area_embedding=[1.0, 0.0, 0.0],
        included_embeddings=[[1.0, 1.0, 0.0], [1.0, 1.0, 0.0]],
        excluded_embeddings=[[0.0, 2.0, 0.0]],
    )
    assert pref is not None
    # combined = [1,0,0] + [1,1,0] - 0.5*[0,2,0] = [2, 0, 0] -> normalized [1, 0, 0]
    assert math.isclose(pref[0], 1.0, rel_tol=1e-6)
    assert math.isclose(pref[1], 0.0, abs_tol=1e-6)
    assert math.isclose(pref[2], 0.0, abs_tol=1e-6)

    assert compute_preference_embedding(None, [], []) is None


class _FakeRepo:
    def __init__(
        self,
        areas: list[dict[str, Any]],
        candidates_by_area: dict[str, list[dict[str, Any]]],
    ) -> None:
        self.areas = areas
        self.candidates_by_area = candidates_by_area
        self.scan_runs: list[dict[str, Any]] = []
        self.finished_runs: list[dict[str, Any]] = []
        self.updated_states: dict[str, dict[str, Any]] = {}
        self.updated_query_configs: dict[str, dict[str, Any]] = {}
        self.works: dict[str, dict[str, Any]] = {}
        self.updated_work_metadata: list[tuple[str, NormalizedWork, list[float] | None]] = []
        self.upserted_candidates: list[dict[str, Any]] = []
        self._work_seq = 1

    def list_active_areas(self, area_id: str | None = None) -> list[dict[str, Any]]:
        if area_id:
            return [a for a in self.areas if a["id"] == area_id]
        return list(self.areas)

    def create_scan_run(self, area_id: str) -> dict[str, Any]:
        run = {"id": f"run-{len(self.scan_runs) + 1}", "area_id": area_id, "status": "running"}
        self.scan_runs.append(run)
        return run

    def finish_scan_run(
        self,
        run_id: str,
        status: str,
        candidates_found: int,
        candidates_added: int,
        stats: dict[str, Any],
        error_message: str | None = None,
    ) -> None:
        self.finished_runs.append(
            {
                "run_id": run_id,
                "status": status,
                "candidates_found": candidates_found,
                "candidates_added": candidates_added,
                "stats": stats,
                "error_message": error_message,
            }
        )

    def list_area_candidates(
        self,
        area_id: str,
        decision: str | None = None,
    ) -> list[dict[str, Any]]:
        rows = self.candidates_by_area.get(area_id, [])
        if decision is not None:
            return [r for r in rows if r.get("decision") == decision]
        return list(rows)

    def update_area_scan_state(
        self,
        area_id: str,
        preference_embedding: list[float] | None,
        query_config: dict[str, Any] | None = None,
    ) -> None:
        self.updated_states[area_id] = {
            "preference_embedding": preference_embedding,
            "query_config": query_config,
        }

    def update_area_query_config(
        self,
        area_id: str,
        query_config: dict[str, Any],
    ) -> None:
        self.updated_query_configs[area_id] = dict(query_config)

    def find_or_upsert_work(
        self,
        work: NormalizedWork,
        embedding: list[float] | None = None,
    ) -> tuple[dict[str, Any], bool]:
        key = work.doi or work.arxiv_id or work.title_fingerprint
        if key in self.works:
            return self.works[key], False
        row = {
            "id": f"work-{self._work_seq}",
            "title": work.title,
            "doi": work.doi,
            "arxiv_id": work.arxiv_id,
            "embedding": embedding,
        }
        self._work_seq += 1
        self.works[key] = row
        return row, True

    def update_work_metadata(
        self,
        work_id: str,
        work: NormalizedWork,
        embedding: list[float] | None = None,
    ) -> dict[str, Any]:
        self.updated_work_metadata.append((work_id, work, embedding))
        existing: dict[str, Any] = {"id": work_id}
        for rows in self.candidates_by_area.values():
            for cand in rows:
                w = cand.get("works")
                if isinstance(w, dict) and str(w.get("id")) == work_id:
                    existing = dict(w)
                    break
        updated = {**existing}
        if work.title and (
            not updated.get("title") or str(updated.get("title")).startswith("Seed paper (")
        ):
            updated["title"] = work.title
        for field in ("doi", "arxiv_id", "pmid", "openalex_id", "s2_paper_id", "oa_url", "venue"):
            val = getattr(work, field)
            if val and not updated.get(field):
                updated[field] = val
        if work.abstract and not updated.get("abstract"):
            updated["abstract"] = work.abstract
        if work.title_fingerprint and not updated.get("title_fingerprint"):
            updated["title_fingerprint"] = work.title_fingerprint
        if embedding is not None:
            updated["embedding"] = embedding
        return updated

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
        row = {
            "area_id": area_id,
            "work_id": work_id,
            "scan_run_id": scan_run_id,
            "discovery_channels": channels,
            "relevance_score": relevance_score,
            "match_rationale": match_rationale,
            "tldr": tldr,
            "is_seed": is_seed,
            "decision": decision,
            "exclude_reason": exclude_reason,
            "decided_at": decided_at,
        }
        self.upserted_candidates.append(row)
        return row


def test_run_area_discovery_dedup_skip_and_graceful_degradation() -> None:
    settings = _make_settings(daily_triage_limit_per_area=2)
    area = {
        "id": "area-1",
        "name": "Protein Design",
        "description": "Generative models for de novo protein design.",
        "query_config": {
            "keywords": ["my protein keyword"],
            "exclude_terms": ["clinical trial"],
            "biorxiv_categories": ["synthetic biology"],
        },
    }
    existing_candidates = [
        {
            "work_id": "seed-1",
            "decision": "included",
            "is_seed": True,
            "works": {
                "id": "seed-1",
                "title": "RFdiffusion Seed",
                "doi": "10.1000/seed",
                "openalex_id": "W100",
                "embedding": "[1.0, 0.0, 0.0]",
            },
        },
        {
            "work_id": "exc-1",
            "decision": "excluded",
            "is_seed": False,
            "works": {
                "id": "exc-1",
                "title": "Unrelated Review",
                "doi": "10.1000/exc",
                "embedding": [0.0, 1.0, 0.0],
            },
        },
    ]
    repo = _FakeRepo([area], {"area-1": existing_candidates})

    gemini = MagicMock()
    gemini.embed_text.return_value = [1.0, 0.0, 0.0]
    gemini.suggest_area_refinement.return_value = AreaRefinementOutput(
        description="Refined protein design scope centered on RFdiffusion.",
        search_queries=["de novo protein design"],
        keywords=["protein design", "diffusion backbones"],
        arxiv_categories=["q-bio.BM"],
        biorxiv_categories=["synthetic biology"],
        exclude_terms=["clinical trial"],
        rationale="Focused on diffusion backbone seeds.",
    )
    gemini.embed_texts.side_effect = lambda texts: [[0.95, 0.05, 0.0] for _ in texts]
    gemini.generate_triage_card.side_effect = lambda **kw: TriageCardOutput(
        relevance_score=0.92,
        tldr=f"TLDR for {kw['work'].title}",
        match_rationale="Strong match to protein design.",
    )

    oa_client = MagicMock()
    oa_client.search_works = AsyncMock(
        return_value=[
            # Duplicate of seed -> must be skipped
            NormalizedWork(
                title="RFdiffusion Seed",
                doi="10.1000/seed",
                discovery_channel="openalex_search",
            ),
            # Fresh paper also surfaced on arXiv -> merged channels
            NormalizedWork(
                title="Flow Matching for Backbones",
                doi="10.1000/flow",
                abstract="New flow matching method.",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
            # Should be filtered by exclude_terms
            NormalizedWork(
                title="Clinical Trial of Peptide Drug",
                doi="10.1000/trial",
                abstract="Phase 2 clinical trial.",
                discovery_channel="openalex_search",
            ),
        ]
    )
    oa_client.get_citing_works = AsyncMock(
        return_value=[
            NormalizedWork(
                title="Citing Paper on Folding",
                doi="10.1000/cite",
                abstract="Cites seed.",
                published_at=date.today(),
                discovery_channel="openalex_citations",
            )
        ]
    )

    arxiv_client = MagicMock()
    arxiv_client.search = AsyncMock(
        return_value=[
            NormalizedWork(
                title="Flow Matching for Backbones",
                doi="https://doi.org/10.1000/FLOW",
                arxiv_id="2612.11111",
                published_at=date.today(),
                discovery_channel="arxiv_search",
            )
        ]
    )

    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(side_effect=RuntimeError("bioRxiv timeout"))

    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(
        return_value=[
            NormalizedWork(
                title="Extra Lower-Priority Paper",
                doi="10.1000/extra",
                abstract="Another paper.",
                discovery_channel="europe_pmc_search",
            )
        ]
    )

    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])

    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )

    assert result["status"] == "completed"
    assert result["candidates_found"] == 3  # flow, cite, extra (seed & trial excluded)
    assert result["candidates_added"] == 2  # capped by daily_triage_limit_per_area=2
    assert "biorxiv_search" in result["stats"]["errors"]

    all_channels = [c["discovery_channels"] for c in repo.upserted_candidates]
    assert ["arxiv_search", "openalex_search"] in all_channels
    assert repo.finished_runs[-1]["status"] == "completed"
    assert repo.updated_states["area-1"]["preference_embedding"] is not None
    saved_cfg = repo.updated_states["area-1"]["query_config"]
    # Active user keys remain strictly untouched; proposal lives in pending_suggestions.
    assert saved_cfg["keywords"] == ["my protein keyword"]
    assert saved_cfg["exclude_terms"] == ["clinical trial"]
    assert saved_cfg["biorxiv_categories"] == ["synthetic biology"]
    assert "search_queries" not in saved_cfg
    pending = saved_cfg["pending_suggestions"]
    assert pending["source"] == "initial_scan"
    assert pending["search_queries"] == ["de novo protein design"]
    assert pending["keywords"] == ["protein design", "diffusion backbones"]
    assert pending["description"] == "Refined protein design scope centered on RFdiffusion."
    assert pending["rationale"] == "Focused on diffusion backbone seeds."
    assert pending["seed_count"] == 1
    assert pending["excluded_count"] == 1


def test_run_all_areas_discovery_isolates_failures(monkeypatch: pytest.MonkeyPatch) -> None:
    settings = _make_settings()
    areas = [
        {"id": "a1", "name": "Area One", "description": "desc 1"},
        {"id": "a2", "name": "Area Two", "description": "desc 2"},
    ]
    repo = _FakeRepo(areas, {})
    gemini = MagicMock()

    def fake_run(area: dict[str, Any], **_kw: Any) -> dict[str, Any]:
        if area["id"] == "a1":
            raise RuntimeError("boom")
        return {
            "area_id": "a2",
            "area_name": "Area Two",
            "status": "completed",
            "candidates_added": 3,
        }

    monkeypatch.setattr("app.pipelines.discovery.run_area_discovery", fake_run)
    results = run_all_areas_discovery(
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
    )
    assert len(results) == 2
    assert results[0]["status"] == "failed"
    assert results[1]["status"] == "completed"
    assert results[1]["candidates_added"] == 3


@pytest.mark.asyncio
async def test_openalex_get_work_by_doi() -> None:
    settings = _make_settings(openalex_email="test@example.org")
    payload = {
        "id": "https://openalex.org/W555666",
        "display_name": "AlphaFold 3 Structure Prediction",
        "doi": "https://doi.org/10.1038/s41586-024-07487-w",
        "abstract_inverted_index": {"Accurate": [0], "biomolecular": [1], "prediction.": [2]},
        "authorships": [{"author": {"display_name": "John Jumper"}}],
        "publication_date": "2024-05-08",
        "primary_location": {"source": {"display_name": "Nature"}},
        "open_access": {"is_oa": True, "oa_status": "hybrid"},
    }
    mock_http = MagicMock()
    mock_http.get = AsyncMock(
        return_value=httpx.Response(
            200,
            json=payload,
            request=httpx.Request(
                "GET", "https://api.openalex.org/works/https://doi.org/10.1038/s41586-024-07487-w"
            ),
        )
    )
    client = OpenAlexClient(settings, client=mock_http)

    work = await client.get_work_by_doi("https://doi.org/10.1038/S41586-024-07487-W")
    assert work is not None
    assert work.openalex_id == "W555666"
    assert work.doi == "10.1038/s41586-024-07487-w"
    assert work.title == "AlphaFold 3 Structure Prediction"
    assert work.abstract == "Accurate biomolecular prediction."
    assert work.discovery_channel == "seed"
    called_url = mock_http.get.await_args.args[0]
    assert called_url == "https://api.openalex.org/works/https://doi.org/10.1038/s41586-024-07487-w"

    mock_http.get = AsyncMock(
        return_value=httpx.Response(
            404,
            request=httpx.Request(
                "GET", "https://api.openalex.org/works/https://doi.org/10.1000/missing"
            ),
        )
    )
    assert await client.get_work_by_doi("10.1000/missing") is None

    mock_http.get = AsyncMock(
        return_value=httpx.Response(
            200,
            json={},
            request=httpx.Request(
                "GET", "https://api.openalex.org/works/https://doi.org/10.1000/empty"
            ),
        )
    )
    assert await client.get_work_by_doi("10.1000/empty") is None

    mock_http.get = AsyncMock()
    assert await client.get_work_by_doi("not-a-doi") is None
    mock_http.get.assert_not_awaited()


@pytest.mark.asyncio
async def test_arxiv_get_arxiv_by_id() -> None:
    xml_ok = """<?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
      <entry>
        <id>http://arxiv.org/abs/2612.99999v3</id>
        <published>2026-12-10T00:00:00Z</published>
        <title>Diffusion on Riemannian Manifolds</title>
        <summary>Geometric generative modeling.</summary>
        <author><name>Emmy Noether</name></author>
      </entry>
    </feed>"""
    mock_http = MagicMock()
    mock_http.get = AsyncMock(
        return_value=httpx.Response(
            200,
            text=xml_ok,
            request=httpx.Request("GET", "https://export.arxiv.org/api/query"),
        )
    )
    client = ArxivClient(client=mock_http)

    work = await client.get_arxiv_by_id("arXiv:2612.99999v3.pdf")
    assert work is not None
    assert work.arxiv_id == "2612.99999"
    assert work.title == "Diffusion on Riemannian Manifolds"
    assert work.abstract == "Geometric generative modeling."
    assert work.discovery_channel == "seed"
    assert mock_http.get.await_args.kwargs["params"] == {"id_list": "2612.99999"}

    xml_err = """<?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom">
      <entry>
        <id>http://arxiv.org/api/errors#incorrect_id_format</id>
        <title>Error</title>
        <summary>incorrect id format</summary>
      </entry>
    </feed>"""
    mock_http.get = AsyncMock(
        return_value=httpx.Response(
            200,
            text=xml_err,
            request=httpx.Request("GET", "https://export.arxiv.org/api/query"),
        )
    )
    assert await client.get_arxiv_by_id("2612.00000") is None

    mock_http.get = AsyncMock()
    assert await client.get_arxiv_by_id("   ") is None
    mock_http.get.assert_not_awaited()


def test_update_work_metadata_preserves_ids_and_replaces_placeholder() -> None:
    store: dict[str, dict[str, Any]] = {
        "w-1": {
            "id": "w-1",
            "title": "Seed paper (10.1000/abc)",
            "doi": "10.1000/abc",
            "arxiv_id": None,
            "openalex_id": None,
            "abstract": None,
            "authors": [],
            "title_fingerprint": None,
            "embedding": None,
            "metadata": {"source": "manual"},
        }
    }
    captured_updates: list[dict[str, Any]] = []

    class _FakeQuery:
        def __init__(self) -> None:
            self._eq_id: str | None = None
            self._update_payload: dict[str, Any] | None = None

        def select(self, _cols: str) -> "_FakeQuery":
            return self

        def update(self, payload: dict[str, Any]) -> "_FakeQuery":
            self._update_payload = payload
            return self

        def eq(self, _col: str, val: str) -> "_FakeQuery":
            self._eq_id = val
            return self

        def limit(self, _n: int) -> "_FakeQuery":
            return self

        def execute(self) -> Any:
            row = store.get(self._eq_id or "")
            if self._update_payload is not None and row is not None:
                captured_updates.append(dict(self._update_payload))
                row.update(self._update_payload)
                return MagicMock(data=[dict(row)])
            return MagicMock(data=[dict(row)] if row else [])

    fake_sb = MagicMock()
    fake_sb.table.return_value = _FakeQuery()
    repo = SkimRepository(_make_settings(), client=fake_sb)

    hydrated = NormalizedWork(
        title="Real Paper Title",
        abstract="Detailed abstract.",
        doi="10.9999/should-not-overwrite",
        arxiv_id="2612.12345v2",
        openalex_id="https://openalex.org/W4242",
        authors=[Author(name="Ada Lovelace")],
        metadata={"cited_by_count": 10},
    )
    updated = repo.update_work_metadata("w-1", hydrated, embedding=[0.1, 0.2, 0.3])
    assert updated["title"] == "Real Paper Title"
    assert updated["doi"] == "10.1000/abc"  # preserved existing non-null ID
    assert updated["arxiv_id"] == "2612.12345"
    assert updated["openalex_id"] == "W4242"
    assert updated["abstract"] == "Detailed abstract."
    assert updated["title_fingerprint"] == "real paper title"
    assert updated["embedding"] == [0.1, 0.2, 0.3]
    assert updated["metadata"] == {"source": "manual", "cited_by_count": 10}


def test_run_area_discovery_hydrates_doi_and_arxiv_seeds() -> None:
    settings = _make_settings(daily_triage_limit_per_area=5)
    area = {
        "id": "area-1",
        "name": "Geometric ML",
        "description": "Equivariant and manifold generative models.",
        "query_config": {"search_queries": ["geometric generative model"]},
    }
    existing_candidates = [
        {
            "work_id": "seed-doi",
            "decision": "included",
            "is_seed": True,
            "works": {
                "id": "seed-doi",
                "title": "Seed paper (10.1000/doi-seed)",
                "doi": "10.1000/doi-seed",
                "openalex_id": None,
                "abstract": None,
                "embedding": None,
            },
        },
        {
            "work_id": "seed-arxiv",
            "decision": "included",
            "is_seed": True,
            "works": {
                "id": "seed-arxiv",
                "title": "Seed paper (2612.99999)",
                "doi": None,
                "arxiv_id": "2612.99999",
                "abstract": None,
                "embedding": None,
            },
        },
        {
            "work_id": "seed-embed-only",
            "decision": "included",
            "is_seed": True,
            "works": {
                "id": "seed-embed-only",
                "title": "Already Fetched Seed",
                "doi": "10.1000/has-meta",
                "openalex_id": "W777",
                "abstract": "Already has abstract.",
                "embedding": None,
            },
        },
        {
            "work_id": "seed-fail",
            "decision": "included",
            "is_seed": True,
            "works": {
                "id": "seed-fail",
                "title": "Seed paper (10.1000/fail)",
                "doi": "10.1000/fail",
                "openalex_id": None,
                "abstract": None,
                "embedding": None,
            },
        },
    ]
    repo = _FakeRepo([area], {"area-1": existing_candidates})

    gemini = MagicMock()
    # Area embedding points along y-axis; hydrated seed embeddings point along x-axis.
    gemini.embed_text.side_effect = lambda text: (
        [0.0, 1.0, 0.0] if "Geometric ML" in text else [1.0, 0.0, 0.0]
    )
    gemini.embed_texts.side_effect = lambda texts: [[0.9, 0.1, 0.0] for _ in texts]
    gemini.generate_triage_card.side_effect = lambda **kw: TriageCardOutput(
        relevance_score=0.88,
        tldr=f"TLDR for {kw['work'].title}",
        match_rationale="Matches hydrated seed.",
    )

    oa_client = MagicMock()

    async def fake_oa_by_doi(doi: str) -> NormalizedWork | None:
        if doi == "10.1000/fail":
            raise RuntimeError("OpenAlex 500")
        if doi == "10.1000/doi-seed":
            return NormalizedWork(
                title="Equivariant Diffusion Seed",
                abstract="Hydrated DOI seed abstract.",
                doi="10.1000/doi-seed",
                openalex_id="W555",
                discovery_channel="seed",
            )
        return None

    oa_client.get_work_by_doi = AsyncMock(side_effect=fake_oa_by_doi)
    oa_client.search_works = AsyncMock(
        return_value=[
            # Matches hydrated seed's OpenAlex ID -> must be skipped!
            NormalizedWork(
                title="Equivariant Diffusion Seed Copy",
                openalex_id="W555",
                discovery_channel="openalex_search",
            ),
            NormalizedWork(
                title="New Geometric Model",
                doi="10.1000/fresh",
                abstract="Fresh paper.",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
        ]
    )
    oa_client.get_citing_works = AsyncMock(return_value=[])

    arxiv_client = MagicMock()
    arxiv_client.get_arxiv_by_id = AsyncMock(
        return_value=NormalizedWork(
            title="Riemannian Flow Seed",
            abstract="Hydrated arXiv seed abstract.",
            arxiv_id="2612.99999",
            discovery_channel="seed",
        )
    )
    arxiv_client.search = AsyncMock(return_value=[])

    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(return_value=[])
    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(return_value=[])
    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])

    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )

    assert result["status"] == "completed"
    assert result["stats"]["seeds_hydrated"] == 3
    assert "seed_hydration:seed-fail" in result["stats"]["errors"]

    # seed-embed-only must NOT trigger external OpenAlex fetch
    doi_calls = [call.args[0] for call in oa_client.get_work_by_doi.await_args_list]
    assert doi_calls == ["10.1000/doi-seed", "10.1000/fail"]
    arxiv_client.get_arxiv_by_id.assert_awaited_once_with("2612.99999")

    # Updated work metadata saved for all 3 hydrated seeds
    assert {wid for wid, _, _ in repo.updated_work_metadata} == {
        "seed-doi",
        "seed-arxiv",
        "seed-embed-only",
    }

    # Newly hydrated OpenAlex ID and existing OpenAlex ID feed citation expansion immediately
    oa_citing_ids = oa_client.get_citing_works.await_args.args[0]
    assert "W555" in oa_citing_ids
    assert "W777" in oa_citing_ids

    # Hydrated DOI/arXiv IDs feed S2 expansion
    s2_pos_ids = s2_client.get_recommendations.await_args.kwargs["positive_paper_ids"]
    assert "DOI:10.1000/doi-seed" in s2_pos_ids
    assert "ARXIV:2612.99999" in s2_pos_ids

    # Preference embedding incorporates hydrated [1, 0, 0] seed embeddings
    pref = repo.updated_states["area-1"]["preference_embedding"]
    assert pref is not None
    assert pref[0] > 0.5

    # Duplicate matching newly hydrated seed OpenAlex ID W555 is skipped
    assert result["candidates_found"] == 1
    assert result["candidates_added"] == 1


def test_preference_embedding_weights_seeds_2x_over_priority2() -> None:
    # Area = [0, 0, 1], P1 seed = [1, 0, 0], P2 included = [0, 1, 0], excluded = [0, 0, 2]
    # Expected unnormalized: [0,0,1] + 2*[1,0,0] + 1*[0,1,0] - 0.5*[0,0,2] = [2, 1, 0]
    pref = compute_preference_embedding(
        area_embedding=[0.0, 0.0, 1.0],
        included_embeddings=[[0.0, 1.0, 0.0]],
        excluded_embeddings=[[0.0, 0.0, 2.0]],
        seed_embeddings=[[1.0, 0.0, 0.0]],
    )
    assert pref is not None
    norm = math.sqrt(5.0)
    assert math.isclose(pref[0], 2.0 / norm, rel_tol=1e-6)
    assert math.isclose(pref[1], 1.0 / norm, rel_tol=1e-6)
    assert math.isclose(pref[2], 0.0, abs_tol=1e-6)

    # Backwards compatible when seed_embeddings is omitted (None)
    pref_legacy = compute_preference_embedding(
        area_embedding=[1.0, 0.0, 0.0],
        included_embeddings=[[0.0, 1.0, 0.0]],
        excluded_embeddings=[],
    )
    assert pref_legacy is not None
    assert math.isclose(pref_legacy[0], 1.0 / math.sqrt(2.0), rel_tol=1e-6)
    assert math.isclose(pref_legacy[1], 1.0 / math.sqrt(2.0), rel_tol=1e-6)


def test_run_area_discovery_orders_p1_seeds_first_and_weights_2x() -> None:
    settings = _make_settings(daily_triage_limit_per_area=2)
    area = {
        "id": "area-p1",
        "name": "Spatial Omics",
        "description": "Spatial transcriptomics methods.",
        "query_config": {"search_queries": ["spatial transcriptomics"]},
    }
    # Deliberately list P2 before P1 seeds to verify partitioning puts P1 first.
    existing_candidates = [
        {
            "work_id": "p2-1",
            "decision": "included",
            "priority": 2,
            "is_seed": False,
            "works": {
                "id": "p2-1",
                "title": "Standard Included Paper",
                "doi": "10.1000/p2-1",
                "openalex_id": "W200",
                "embedding": [0.0, 1.0, 0.0],
            },
        },
        {
            "work_id": "p1-1",
            "decision": "included",
            "priority": 1,
            "is_seed": False,  # priority=1 alone must qualify as P1 seed
            "works": {
                "id": "p1-1",
                "title": "Priority 1 Seed Paper",
                "doi": "10.1000/p1-1",
                "openalex_id": "W100",
                "embedding": [1.0, 0.0, 0.0],
            },
        },
    ]
    repo = _FakeRepo([area], {"area-p1": existing_candidates})
    gemini = MagicMock()
    gemini.embed_text.return_value = [0.0, 0.0, 1.0]
    gemini.embed_texts.return_value = []

    oa_client = MagicMock()
    oa_client.search_works = AsyncMock(return_value=[])
    oa_client.get_citing_works = AsyncMock(return_value=[])
    arxiv_client = MagicMock()
    arxiv_client.search = AsyncMock(return_value=[])
    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(return_value=[])
    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(return_value=[])
    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])

    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )

    assert result["status"] == "completed"
    assert result["stats"]["seed_count"] == 1
    assert result["stats"]["priority2_count"] == 1

    # P1 seed OpenAlex ID and S2 ID must precede P2
    assert oa_client.get_citing_works.await_args.args[0] == ["W100", "W200"]
    assert s2_client.get_recommendations.await_args.kwargs["positive_paper_ids"] == [
        "DOI:10.1000/p1-1",
        "DOI:10.1000/p2-1",
    ]
    s2_cite_order = [call.args[0] for call in s2_client.get_citations.await_args_list]
    assert s2_cite_order == ["DOI:10.1000/p1-1", "DOI:10.1000/p2-1"]

    # Preference embedding has x (seed, 2x) strictly greater than y (P2, 1x)
    pref = repo.updated_states["area-p1"]["preference_embedding"]
    assert pref is not None
    assert math.isclose(pref[0], 2.0 * pref[1], rel_tol=1e-6)


@pytest.mark.asyncio
async def test_openalex_historical_pagination_sort_and_seen_skip() -> None:
    settings = _make_settings(openalex_email="test@example.org")
    search_calls: list[dict[str, Any]] = []

    def _oa_item(idx: int) -> dict[str, Any]:
        return {
            "id": f"https://openalex.org/W{idx}",
            "display_name": f"Paper {idx}",
            "doi": f"https://doi.org/10.1000/oa-{idx}",
            "publication_date": "2023-05-01",
        }

    async def fake_search_get(url: str, params: dict[str, Any], timeout: float) -> httpx.Response:
        search_calls.append(dict(params))
        page = params.get("page", 1)
        if page == 1:
            results = [_oa_item(1), _oa_item(2)]
        elif page == 2:
            results = [_oa_item(3), _oa_item(4)]
        else:
            results = [_oa_item(5)]
        return httpx.Response(200, json={"results": results}, request=httpx.Request("GET", url))

    mock_http = MagicMock()
    mock_http.get = AsyncMock(side_effect=fake_search_get)
    client = OpenAlexClient(settings, client=mock_http)

    # Mark W1 and W2 as already seen -> page 1 yields 0 new, so page 2 is fetched.
    # Page 2 yields 2 new (W3, W4) -> hits target_new=2 and stops before page 3!
    found = await client.search_works(
        "protein diffusion",
        from_date=date(2020, 1, 1),
        per_page=2,
        sort="relevance_score:desc",
        max_pages=4,
        is_seen=lambda w: w.openalex_id in {"W1", "W2"},
        target_new=2,
    )
    assert [w.openalex_id for w in found] == ["W1", "W2", "W3", "W4"]
    assert len(search_calls) == 2
    assert search_calls[0]["sort"] == "relevance_score:desc"
    assert "page" not in search_calls[0]
    assert search_calls[1]["page"] == 2

    cite_calls: list[dict[str, Any]] = []

    async def fake_cite_get(url: str, params: dict[str, Any], timeout: float) -> httpx.Response:
        cite_calls.append(dict(params))
        page = params.get("page", 1)
        results = [_oa_item(10), _oa_item(11)] if page == 1 else [_oa_item(12)]
        return httpx.Response(200, json={"results": results}, request=httpx.Request("GET", url))

    mock_http.get = AsyncMock(side_effect=fake_cite_get)
    citing = await client.get_citing_works(
        ["W100"],
        from_date=date(2020, 1, 1),
        per_page=2,
        sort="cited_by_count:desc",
        max_pages=3,
        is_seen=lambda w: w.openalex_id == "W10",
        target_new=2,
    )
    assert [w.openalex_id for w in citing] == ["W10", "W11", "W12"]
    assert len(cite_calls) == 2
    assert cite_calls[0]["sort"] == "cited_by_count:desc"
    assert cite_calls[1]["page"] == 2


@pytest.mark.asyncio
async def test_europe_pmc_cursor_pagination_and_relevance_sort() -> None:
    epmc_calls: list[dict[str, Any]] = []

    def _epmc_item(idx: int) -> dict[str, Any]:
        return {
            "title": f"EPMC Paper {idx}",
            "doi": f"10.1000/epmc-{idx}",
            "pmid": str(1000 + idx),
            "firstPublicationDate": "2022-03-10",
        }

    async def fake_get(url: str, params: dict[str, Any], timeout: float) -> httpx.Response:
        epmc_calls.append(dict(params))
        cursor = params.get("cursorMark")
        if cursor == "*":
            payload = {
                "nextCursorMark": "cursor-2",
                "resultList": {"result": [_epmc_item(1), _epmc_item(2)]},
            }
        elif cursor == "cursor-2":
            payload = {
                "nextCursorMark": "cursor-3",
                "resultList": {"result": [_epmc_item(3), _epmc_item(4)]},
            }
        else:
            payload = {"nextCursorMark": "cursor-3", "resultList": {"result": []}}
        return httpx.Response(200, json=payload, request=httpx.Request("GET", url))

    mock_http = MagicMock()
    mock_http.get = AsyncMock(side_effect=fake_get)
    client = EuropePMCClient(client=mock_http)

    works = await client.search(
        "spatial transcriptomics",
        from_date=date(2020, 1, 1),
        page_size=2,
        sort_by="relevance",
        max_pages=4,
        is_seen=lambda w: w.pmid == "1001",
        target_new=3,
    )
    assert [w.pmid for w in works] == ["1001", "1002", "1003", "1004"]
    assert len(epmc_calls) == 2
    assert "sort" not in epmc_calls[0]
    assert epmc_calls[0]["cursorMark"] == "*"
    assert epmc_calls[1]["cursorMark"] == "cursor-2"


@pytest.mark.asyncio
async def test_arxiv_relevance_pagination_vs_submitted_date_early_stop() -> None:
    def _feed(entries: list[tuple[str, str, str]]) -> str:
        body = "".join(
            f"""
            <entry>
              <id>http://arxiv.org/abs/{aid}</id>
              <published>{pub}T00:00:00Z</published>
              <title>{title}</title>
              <summary>Summary for {title}.</summary>
            </entry>"""
            for aid, pub, title in entries
        )
        return f'<?xml version="1.0" encoding="UTF-8"?><feed xmlns="http://www.w3.org/2005/Atom">{body}</feed>'

    page_1_old = _feed(
        [
            ("1901.00001v1", "2019-01-01", "Old One"),
            ("1901.00002v1", "2019-01-02", "Old Two"),
        ]
    )
    page_2_recent = _feed(
        [
            ("2501.00003v1", "2025-01-03", "Recent One"),
            ("2501.00004v1", "2025-01-04", "Recent Two"),
        ]
    )

    rel_calls: list[dict[str, Any]] = []

    async def fake_rel_get(url: str, params: dict[str, Any], timeout: float) -> httpx.Response:
        rel_calls.append(dict(params))
        text = page_1_old if params.get("start", 0) == 0 else page_2_recent
        return httpx.Response(200, text=text, request=httpx.Request("GET", url))

    mock_http = MagicMock()
    mock_http.get = AsyncMock(side_effect=fake_rel_get)
    client = ArxivClient(client=mock_http)

    # sortBy=relevance must NOT stop early when page 1 entries are all older than from_date
    rel_works = await client.search(
        queries=["diffusion"],
        from_date=date(2024, 1, 1),
        max_results=2,
        sort_by="relevance",
        max_pages=2,
    )
    assert len(rel_calls) == 2
    assert rel_calls[0]["sortBy"] == "relevance"
    assert "start" not in rel_calls[0]
    assert rel_calls[1]["start"] == 2
    assert [w.arxiv_id for w in rel_works] == ["2501.00003", "2501.00004"]

    # sortBy=submittedDate MUST stop early when page 1 yields zero entries >= from_date
    date_calls: list[dict[str, Any]] = []

    async def fake_date_get(url: str, params: dict[str, Any], timeout: float) -> httpx.Response:
        date_calls.append(dict(params))
        return httpx.Response(200, text=page_1_old, request=httpx.Request("GET", url))

    mock_http.get = AsyncMock(side_effect=fake_date_get)
    date_works = await client.search(
        queries=["diffusion"],
        from_date=date(2024, 1, 1),
        max_results=2,
        sort_by="submittedDate",
        max_pages=3,
    )
    assert len(date_calls) == 1
    assert date_works == []


def test_list_area_candidates_paginates_past_1000_rows() -> None:
    total_rows = 2350
    all_rows = [{"id": f"c-{i:04d}", "area_id": "area-big", "decision": "pending"} for i in range(total_rows)]
    ranges_seen: list[tuple[int, int]] = []

    class _PagedQuery:
        def __init__(self) -> None:
            self._start: int | None = None
            self._end: int | None = None

        def select(self, _cols: str) -> "_PagedQuery":
            return self

        def eq(self, _col: str, _val: str) -> "_PagedQuery":
            return self

        def order(self, _col: str) -> "_PagedQuery":
            return self

        def range(self, start: int, end: int) -> "_PagedQuery":
            self._start = start
            self._end = end
            ranges_seen.append((start, end))
            return self

        def execute(self) -> Any:
            assert self._start is not None and self._end is not None
            return MagicMock(data=all_rows[self._start : self._end + 1])

    fake_sb = MagicMock()
    fake_sb.table.return_value = _PagedQuery()
    repo = SkimRepository(_make_settings(), client=fake_sb)

    rows = repo.list_area_candidates("area-big")
    assert len(rows) == total_rows
    assert ranges_seen == [(0, 999), (1000, 1999), (2000, 2999)]


def test_auto_decline_option_a_cap_and_threshold_disable() -> None:
    settings = _make_settings(daily_triage_limit_per_area=25)
    area = {
        "id": "area-auto",
        "name": "Cell Atlas",
        "description": "Single-cell foundation models.",
        "query_config": {
            "search_queries": ["single-cell foundation model"],
            "auto_decline_threshold": 0.6,
        },
    }
    repo = _FakeRepo([area], {"area-auto": []})

    gemini = MagicMock()
    gemini.embed_text.return_value = [1.0, 0.0, 0.0]
    gemini.embed_texts.side_effect = lambda texts: [[1.0, 0.0, 0.0] for _ in texts]

    scores_by_title = {
        "High Match": 0.85,
        "Low Match": 0.35,
        "Borderline Match": 0.60,
        "Fourth Paper": 0.99,
    }
    gemini.generate_triage_card.side_effect = lambda **kw: TriageCardOutput(
        relevance_score=scores_by_title[kw["work"].title],
        tldr=f"TLDR {kw['work'].title}",
        match_rationale="Scored.",
    )

    oa_client = MagicMock()
    oa_client.search_works = AsyncMock(
        return_value=[
            NormalizedWork(
                title="High Match",
                doi="10.1000/high",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
            NormalizedWork(
                title="Low Match",
                doi="10.1000/low",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
            NormalizedWork(
                title="Borderline Match",
                doi="10.1000/border",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
            NormalizedWork(
                title="Fourth Paper",
                doi="10.1000/fourth",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
        ]
    )
    oa_client.get_citing_works = AsyncMock(return_value=[])
    arxiv_client = MagicMock()
    arxiv_client.search = AsyncMock(return_value=[])
    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(return_value=[])
    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(return_value=[])
    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])

    # Option A cap = 3 -> evaluates 3 papers total (2 pending + 1 auto-declined).
    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        max_candidates=3,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )

    assert result["status"] == "completed"
    assert result["candidates_found"] == 4
    assert result["candidates_added"] == 2
    assert result["auto_declined"] == 1
    assert result["stats"]["auto_declined"] == 1
    assert result["stats"]["evaluated_count"] == 3
    assert result["stats"]["selected_for_triage"] == 3
    assert result["stats"]["max_candidates"] == 3
    assert result["stats"]["auto_decline_threshold"] == 0.6

    by_work_id = {c["work_id"]: c for c in repo.upserted_candidates}
    declined = [c for c in by_work_id.values() if c["decision"] == "excluded"]
    assert len(declined) == 1
    assert declined[0]["exclude_reason"] == AUTO_DECLINE_EXCLUDE_REASON
    assert declined[0]["decided_at"] is not None

    # Explicit 0.0 disables the saved area threshold of 0.6.
    repo2 = _FakeRepo([area], {"area-auto": []})
    res_disabled = run_area_discovery(
        area=area,
        repo=repo2,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        max_candidates=3,
        auto_decline_threshold=0.0,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )
    assert res_disabled["stats"]["auto_decline_threshold"] is None
    assert res_disabled["candidates_added"] == 3
    assert res_disabled["auto_declined"] == 0


def test_auto_declined_skipped_on_rescan_and_isolated_from_negative_feedback() -> None:
    settings = _make_settings(daily_triage_limit_per_area=10)
    area = {
        "id": "area-iso",
        "name": "Structural Bio",
        "description": "Cryo-EM and structure prediction.",
        "query_config": {"search_queries": ["cryo-em"]},
    }
    existing_candidates = [
        {
            "work_id": "seed-1",
            "decision": "included",
            "priority": 1,
            "is_seed": True,
            "works": {
                "id": "seed-1",
                "title": "Seed Paper",
                "doi": "10.1000/seed",
                "embedding": [1.0, 0.0, 0.0],
            },
        },
        {
            "work_id": "human-exc",
            "decision": "excluded",
            "exclude_reason": "off_topic",
            "is_seed": False,
            "works": {
                "id": "human-exc",
                "title": "Human Excluded",
                "doi": "10.1000/human-exc",
                "embedding": [0.0, 1.0, 0.0],
            },
        },
        {
            "work_id": "auto-exc",
            "decision": "excluded",
            "exclude_reason": AUTO_DECLINE_EXCLUDE_REASON,
            "is_seed": False,
            "works": {
                "id": "auto-exc",
                "title": "Auto Declined Paper",
                "doi": "10.1000/auto-exc",
                "embedding": [0.0, 0.0, 1.0],
            },
        },
    ]
    repo = _FakeRepo([area], {"area-iso": existing_candidates})
    gemini = MagicMock()
    gemini.embed_text.return_value = [1.0, 0.0, 0.0]
    gemini.embed_texts.side_effect = lambda texts: [[0.9, 0.1, 0.0] for _ in texts]
    gemini.generate_triage_card.return_value = TriageCardOutput(
        relevance_score=0.9,
        tldr="Fresh match",
        match_rationale="Good fit",
    )

    oa_client = MagicMock()
    oa_client.search_works = AsyncMock(
        return_value=[
            NormalizedWork(
                title="Auto Declined Paper",
                doi="10.1000/auto-exc",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
            NormalizedWork(
                title="Brand New Cryo-EM",
                doi="10.1000/fresh",
                published_at=date.today(),
                discovery_channel="openalex_search",
            ),
        ]
    )
    oa_client.get_citing_works = AsyncMock(return_value=[])
    arxiv_client = MagicMock()
    arxiv_client.search = AsyncMock(return_value=[])
    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(return_value=[])
    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(return_value=[])
    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])

    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )

    # Auto-declined paper is skipped on rescan
    assert result["candidates_found"] == 1
    assert result["candidates_added"] == 1
    assert result["stats"]["skipped_existing"] == 1

    # S2 negative_paper_ids contains ONLY the human-excluded paper
    neg_ids = s2_client.get_recommendations.await_args.kwargs["negative_paper_ids"]
    assert neg_ids == ["DOI:10.1000/human-exc"]

    # Preference embedding has zero z-component (auto-declined [0,0,1] was ignored!)
    pref = repo.updated_states["area-iso"]["preference_embedding"]
    assert pref is not None
    assert math.isclose(pref[2], 0.0, abs_tol=1e-6)
    assert pref[1] < 0.0  # human-excluded [0,1,0] subtracted


def test_historical_mode_skips_biorxiv_and_disables_recency_boost() -> None:
    today = date.today()
    recent = NormalizedWork(title="Recent", published_at=today)
    old = NormalizedWork(title="Old", published_at=today - timedelta(days=1200))
    vec = [1.0, 0.0, 0.0]

    # Daily mode boosts recent papers over old papers
    assert _score_candidate(recent, ["openalex_search"], vec, vec, today, is_historical=False) > (
        _score_candidate(old, ["openalex_search"], vec, vec, today, is_historical=False)
    )
    # Historical mode disables the 30-day recency boost completely
    assert math.isclose(
        _score_candidate(recent, ["openalex_search"], vec, vec, today, is_historical=True),
        _score_candidate(old, ["openalex_search"], vec, vec, today, is_historical=True),
        rel_tol=1e-9,
    )

    settings = _make_settings(daily_triage_limit_per_area=25, historical_triage_limit_per_area=100)
    area = {
        "id": "area-hist",
        "name": "Genomics",
        "description": "Long-read sequencing.",
        "query_config": {
            "search_queries": ["q1", "q2", "q3", "q4", "q5"],
            "biorxiv_categories": ["genomics"],
            "arxiv_categories": ["q-bio.GN"],
        },
    }
    repo = _FakeRepo(
        [area],
        {
            "area-hist": [
                {
                    "work_id": "seed-1",
                    "decision": "included",
                    "is_seed": True,
                    "works": {"id": "seed-1", "title": "Seed", "openalex_id": "W1", "doi": "10.1/s"},
                }
            ]
        },
    )
    gemini = MagicMock()
    gemini.embed_text.return_value = [1.0, 0.0, 0.0]
    gemini.embed_texts.return_value = []

    oa_client = MagicMock()
    oa_client.search_works = AsyncMock(return_value=[])
    oa_client.get_citing_works = AsyncMock(return_value=[])
    arxiv_client = MagicMock()
    arxiv_client.search = AsyncMock(return_value=[])
    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(return_value=[])
    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(return_value=[])
    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])

    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=1095,
        openalex_client=oa_client,
        arxiv_client=arxiv_client,
        biorxiv_client=biorxiv_client,
        epmc_client=epmc_client,
        s2_client=s2_client,
    )

    assert result["stats"]["historical_mode"] is True
    assert result["stats"]["max_candidates"] == 100
    assert result["stats"]["biorxiv_skipped_historical"] is True
    assert result["stats"]["channels"]["biorxiv_search"] == 0
    biorxiv_client.search.assert_not_awaited()

    assert len(oa_client.search_works.await_args_list) == 4
    assert oa_client.search_works.await_args.kwargs["sort"] == "relevance_score:desc"
    assert oa_client.search_works.await_args.kwargs["per_page"] == 100
    assert oa_client.search_works.await_args.kwargs["max_pages"] == 8
    assert oa_client.get_citing_works.await_args.kwargs["sort"] == "cited_by_count:desc"
    assert oa_client.get_citing_works.await_args.kwargs["per_page"] == 100
    assert oa_client.get_citing_works.await_args.kwargs["max_pages"] == 5
    assert len(epmc_client.search.await_args_list) == 3
    assert epmc_client.search.await_args.kwargs["sort_by"] == "relevance"
    assert epmc_client.search.await_args.kwargs["page_size"] == 100
    assert epmc_client.search.await_args.kwargs["max_pages"] == 5
    assert arxiv_client.search.await_args.kwargs["sort_by"] == "relevance"
    assert arxiv_client.search.await_args.kwargs["max_results"] == 50
    assert arxiv_client.search.await_args.kwargs["max_pages"] == 4
    assert s2_client.get_citations.await_args.kwargs["limit"] == 50
    assert s2_client.get_recommendations.await_args.kwargs["limit"] == 100


def test_cli_parses_max_candidates_and_auto_decline_threshold() -> None:
    parser = _build_parser()

    scan_args = parser.parse_args(
        [
            "scan",
            "--area-id",
            "area-1",
            "--lookback-days",
            "1825",
            "--max-candidates",
            "100",
            "--auto-decline-threshold",
            "0.55",
        ]
    )
    assert scan_args.command == "scan"
    assert scan_args.lookback_days == 1825
    assert scan_args.max_candidates == 100
    assert math.isclose(scan_args.auto_decline_threshold, 0.55, rel_tol=1e-6)

    daily_args = parser.parse_args(
        [
            "run-daily",
            "--max-candidates",
            "50",
            "--auto-decline-threshold",
            "0.4",
        ]
    )
    assert daily_args.command == "run-daily"
    assert daily_args.max_candidates == 50
    assert math.isclose(daily_args.auto_decline_threshold, 0.4, rel_tol=1e-6)

    defaults = parser.parse_args(["scan"])
    assert defaults.max_candidates is None
    assert defaults.auto_decline_threshold is None


def _mock_empty_clients() -> dict[str, MagicMock]:
    oa_client = MagicMock()
    oa_client.search_works = AsyncMock(return_value=[])
    oa_client.get_citing_works = AsyncMock(return_value=[])
    arxiv_client = MagicMock()
    arxiv_client.search = AsyncMock(return_value=[])
    biorxiv_client = MagicMock()
    biorxiv_client.search = AsyncMock(return_value=[])
    epmc_client = MagicMock()
    epmc_client.search = AsyncMock(return_value=[])
    s2_client = MagicMock()
    s2_client.get_citations = AsyncMock(return_value=[])
    s2_client.get_recommendations = AsyncMock(return_value=[])
    return {
        "openalex_client": oa_client,
        "arxiv_client": arxiv_client,
        "biorxiv_client": biorxiv_client,
        "epmc_client": epmc_client,
        "s2_client": s2_client,
    }


def test_initial_scan_without_feedback_preserves_user_config_and_saves_pending() -> None:
    settings = _make_settings()
    area = {
        "id": "area-init",
        "name": "RNA Folding",
        "description": "Deep learning for RNA tertiary structure prediction.",
        "query_config": {"keywords": ["rna folding", "ribozyme"]},
    }
    repo = _FakeRepo([area], {"area-init": []})
    gemini = MagicMock()
    gemini.embed_text.return_value = [1.0, 0.0, 0.0]
    gemini.expand_area_query.return_value = AreaQueryPlan(
        search_queries=["RNA tertiary structure prediction"],
        keywords=["RNA folding", "RNA structure"],
        arxiv_categories=["q-bio.BM"],
        biorxiv_categories=["biophysics"],
        exclude_terms=["microRNA biomarker"],
    )
    clients = _mock_empty_clients()

    result = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        **clients,
    )

    assert result["status"] == "completed"
    gemini.expand_area_query.assert_called_once()
    gemini.suggest_area_refinement.assert_not_called()
    # Discovery still ran using the generated search_queries in memory.
    assert clients["openalex_client"].search_works.await_args.args[0] == (
        "RNA tertiary structure prediction"
    )
    saved_cfg = repo.updated_states["area-init"]["query_config"]
    assert saved_cfg["keywords"] == ["rna folding", "ribozyme"]
    assert "search_queries" not in saved_cfg
    assert "exclude_terms" not in saved_cfg
    pending = saved_cfg["pending_suggestions"]
    assert pending["source"] == "initial_scan"
    assert pending["description"] == area["description"]
    assert pending["rationale"] == (
        "Initial query plan generated from your area description; review and accept to activate."
    )
    assert pending["search_queries"] == ["RNA tertiary structure prediction"]
    assert pending["keywords"] == ["RNA folding", "RNA structure"]


def test_feedback_loop_saves_pending_respects_rejection_and_isolates_errors() -> None:
    settings = _make_settings()
    seed_cand = {
        "work_id": "seed-1",
        "decision": "included",
        "priority": 1,
        "is_seed": True,
        "works": {
            "id": "seed-1",
            "title": "Anchor Seed",
            "doi": "10.1000/s1",
            "embedding": [1.0, 0.0, 0.0],
        },
    }
    assert (
        _compute_feedback_fingerprint(
            [{"id": "work-2"}, {"id": "work-1"}],
            [{"id": "p1"}, {"id": "p2"}, {"id": "p3"}],
            [{"id": "x1"}, {"id": "x2"}, {"id": "x3"}],
        )
        == "84f96920c72418f3"
    )
    fp = _compute_feedback_fingerprint([seed_cand["works"]], [], [])

    # 1. Generates feedback_loop pending_suggestions without touching active keys
    area = {
        "id": "area-fb",
        "name": "Cell Models",
        "description": "Original description.",
        "query_config": {
            "search_queries": ["original query"],
            "keywords": ["original kw"],
        },
    }
    repo = _FakeRepo([area], {"area-fb": [seed_cand]})
    gemini = MagicMock()
    gemini.embed_text.return_value = [1.0, 0.0, 0.0]
    gemini.suggest_area_refinement.return_value = AreaRefinementOutput(
        description="Updated scope description.",
        search_queries=["refined query"],
        keywords=["refined kw"],
        arxiv_categories=["q-bio.QM"],
        biorxiv_categories=[],
        exclude_terms=["review"],
        rationale="Shifted toward seed.",
    )
    res1 = run_area_discovery(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        **_mock_empty_clients(),
    )
    assert res1["status"] == "completed"
    saved_cfg = repo.updated_states["area-fb"]["query_config"]
    assert saved_cfg["search_queries"] == ["original query"]
    assert saved_cfg["keywords"] == ["original kw"]
    pending = saved_cfg["pending_suggestions"]
    assert pending["source"] == "feedback_loop"
    assert pending["description"] == "Updated scope description."
    assert pending["keywords"] == ["refined kw"]
    assert pending["search_queries"] == ["refined query"]
    assert pending["rationale"] == "Shifted toward seed."
    assert pending["fingerprint"] == fp

    # 2. Skips regenerating when last_suggestion_fingerprint matches (user rejected!)
    area_rejected = {
        "id": "area-rej",
        "name": "Cell Models",
        "description": "Original description.",
        "query_config": {
            "search_queries": ["original query"],
            "keywords": ["original kw"],
            "last_suggestion_fingerprint": fp,
        },
    }
    repo_rej = _FakeRepo([area_rejected], {"area-rej": [seed_cand]})
    gemini.suggest_area_refinement.reset_mock()
    res_rej = run_area_discovery(
        area=area_rejected,
        repo=repo_rej,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        **_mock_empty_clients(),
    )
    assert res_rej["status"] == "completed"
    gemini.suggest_area_refinement.assert_not_called()
    assert "pending_suggestions" not in repo_rej.updated_states["area-rej"]["query_config"]

    # 3. Does not overwrite an existing on_demand suggestion
    area_od = {
        "id": "area-od",
        "name": "Cell Models",
        "description": "Original description.",
        "query_config": {
            "search_queries": ["original query"],
            "pending_suggestions": {"source": "on_demand", "fingerprint": "different-fp"},
        },
    }
    repo_od = _FakeRepo([area_od], {"area-od": [seed_cand]})
    res_od = run_area_discovery(
        area=area_od,
        repo=repo_od,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        **_mock_empty_clients(),
    )
    assert res_od["status"] == "completed"
    gemini.suggest_area_refinement.assert_not_called()
    assert repo_od.updated_states["area-od"]["query_config"]["pending_suggestions"] == {
        "source": "on_demand",
        "fingerprint": "different-fp",
    }

    # 4. Records refinement errors without failing discovery
    repo_err = _FakeRepo([area], {"area-fb": [seed_cand]})
    gemini.suggest_area_refinement.side_effect = RuntimeError("refinement boom")
    res_err = run_area_discovery(
        area=area,
        repo=repo_err,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        lookback_days=7,
        **_mock_empty_clients(),
    )
    assert res_err["status"] == "completed"
    assert "refinement boom" in res_err["stats"]["errors"]["area_refinement"]


def test_generate_area_refinement_suggestion_on_demand_and_cli(capsys: Any) -> None:
    settings = _make_settings()
    area = {
        "id": "area-on-demand",
        "name": "Catalysis",
        "description": "Original catalysis scope.",
        "query_config": {"search_queries": ["het cat"], "keywords": ["catalysis"]},
    }
    candidates = [
        {
            "work_id": "s1",
            "decision": "included",
            "priority": 1,
            "is_seed": True,
            "works": {"id": "s1", "title": "Seed Cat", "abstract": "Seed abs."},
        },
        {
            "work_id": "e-manual",
            "decision": "excluded",
            "exclude_reason": "wrong_scale",
            "works": {"id": "e-manual", "title": "Manual Exc"},
        },
        {
            "work_id": "e-auto",
            "decision": "excluded",
            "exclude_reason": AUTO_DECLINE_EXCLUDE_REASON,
            "works": {"id": "e-auto", "title": "Auto Declined"},
        },
    ]
    repo = _FakeRepo([area], {"area-on-demand": candidates})
    gemini = MagicMock()
    gemini.suggest_area_refinement.return_value = AreaRefinementOutput(
        description="Refined catalysis scope.",
        search_queries=["single-atom catalysis"],
        keywords=["single-atom catalyst"],
        rationale="Focused on seed.",
    )

    out = generate_area_refinement_suggestion(
        area=area,
        repo=repo,  # type: ignore[arg-type]
        gemini=gemini,
        settings=settings,
        model_override="gemini-3.1-pro-preview",
        user_guidance="Focus on single-atom catalysts.",
    )
    assert out["status"] == "completed"
    assert out["source"] == "on_demand"
    assert out["model_used"] == "gemini-3.1-pro-preview"
    assert out["excluded_count"] == 1
    assert "area-on-demand" not in repo.updated_states
    stored = repo.updated_query_configs["area-on-demand"]
    assert stored["search_queries"] == ["het cat"]
    assert stored["keywords"] == ["catalysis"]
    assert stored["pending_suggestions"]["source"] == "on_demand"
    # Verify auto-declined paper was excluded from feedback passed to Gemini
    exc_arg = gemini.suggest_area_refinement.call_args.args[5]
    assert [w["id"] for w in exc_arg] == ["e-manual"]
    assert exc_arg[0]["exclude_reason"] == "wrong_scale"
    assert gemini.suggest_area_refinement.call_args.kwargs["user_guidance"] == (
        "Focus on single-atom catalysts."
    )

    # CLI parser & execution
    parser = _build_parser()
    parsed = parser.parse_args(
        [
            "suggest-refinements",
            "--area-id",
            "area-on-demand",
            "--model",
            "gemini-3.1-pro-preview",
            "--guidance",
            "More theory.",
        ]
    )
    assert parsed.command == "suggest-refinements"
    assert parsed.area_id == "area-on-demand"
    assert parsed.model == "gemini-3.1-pro-preview"
    assert parsed.guidance == "More theory."

    fake_repo = _FakeRepo([area], {"area-on-demand": candidates})
    fake_runtime = (settings, fake_repo, gemini, MagicMock())
    suggest_mock = MagicMock(
        return_value={"area_id": "area-on-demand", "status": "completed", "source": "on_demand"}
    )
    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch("app.pipelines.discovery.generate_area_refinement_suggestion", suggest_mock),
    ):
        rc = main(
            [
                "suggest-refinements",
                "--area-id",
                "area-on-demand",
                "--model",
                "gemini-3.1-pro-preview",
                "--guidance",
                "More theory.",
            ]
        )
    assert rc == 0
    assert suggest_mock.call_args.kwargs["model_override"] == "gemini-3.1-pro-preview"
    assert suggest_mock.call_args.kwargs["user_guidance"] == "More theory."
    payload = json.loads(capsys.readouterr().out)
    assert payload["command"] == "suggest-refinements"
    assert payload["runs_count"] == 1

    with (
        patch("app.cli._init_runtime", return_value=fake_runtime),
        patch(
            "app.pipelines.discovery.generate_area_refinement_suggestion",
            side_effect=RuntimeError("boom"),
        ),
    ):
        rc_fail = main(["suggest-refinements"])
    assert rc_fail == 1
    fail_payload = json.loads(capsys.readouterr().out)
    assert fail_payload["runs"][0]["status"] == "failed"

