import math
from datetime import date
from typing import Any
from unittest.mock import AsyncMock, MagicMock

import httpx
import pytest

from app.config import Settings
from app.db import SkimRepository, parse_vector
from app.models import AreaQueryPlan, Author, NormalizedWork, TriageCardOutput
from app.pipelines.discovery import (
    compute_preference_embedding,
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
        }
        self.upserted_candidates.append(row)
        return row


def test_run_area_discovery_dedup_skip_and_graceful_degradation() -> None:
    settings = _make_settings(daily_triage_limit_per_area=2)
    area = {
        "id": "area-1",
        "name": "Protein Design",
        "description": "Generative models for de novo protein design.",
        "query_config": {},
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
    gemini.expand_area_query.return_value = AreaQueryPlan(
        search_queries=["de novo protein design"],
        keywords=["protein design"],
        arxiv_categories=["q-bio.BM"],
        biorxiv_categories=["synthetic biology"],
        exclude_terms=["clinical trial"],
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
    assert repo.updated_states["area-1"]["query_config"]["search_queries"] == [
        "de novo protein design"
    ]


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

