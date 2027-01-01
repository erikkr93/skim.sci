"""Unit tests for conservative full-text metadata verification and wiring."""

from __future__ import annotations

from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock

from app.db import SkimRepository
from app.fulltext.cascade import FullTextCascade
from app.fulltext.verifier import verify_fulltext_metadata_match
from app.models import FullTextResult


def _sample_work(**overrides: Any) -> dict[str, Any]:
    work: dict[str, Any] = {
        "id": "work-1",
        "title": "Equivariant Flow Matching for De Novo Protein Backbone Generation",
        "authors": [{"name": "Ada Lovelace"}, {"name": "Alan Turing"}],
        "doi": "10.1101/2025.01.10.123456",
        "arxiv_id": "2501.01234",
    }
    work.update(overrides)
    return work


def test_verifier_matches_valid_paper() -> None:
    text = (
        "# Equivariant Flow Matching for De Novo Protein Backbone Generation\n"
        "Ada Lovelace, Alan Turing\n"
        "DOI: 10.1101/2025.01.10.123456\n"
        "## Abstract\n"
        "We present an equivariant flow matching architecture for de novo protein "
        "backbone generation that improves structural fidelity and sampling efficiency "
        "across diverse SCOPe folds without relying on expensive iterative diffusion steps.\n"
        "## Introduction\n"
        "Generative models for protein structures have advanced rapidly in recent years.\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "matched"
    assert res["detected_doi"] == "10.1101/2025.01.10.123456"
    assert res["title_coverage"] >= 0.8
    assert res["title_jaccard"] >= 0.8
    assert res["readable_chars"] >= 250
    assert "T" in res["checked_at"]


def test_verifier_allows_preprint_to_journal_doi_upgrade_with_matching_title() -> None:
    text = (
        "Equivariant Flow Matching for De Novo Protein Backbone Generation\n"
        "Nature Methods\n"
        "https://doi.org/10.1038/s41592-026-09999-1\n"
        "Abstract\n"
        "We introduce a continuous-time flow matching framework on SE(3) for de novo "
        "protein backbone design with rigorous in vitro validation across multiple enzyme "
        "families and zero-shot conditioning on catalytic motifs.\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "matched"
    assert res["detected_doi"] == "10.1038/s41592-026-09999-1"
    assert res["title_coverage"] >= 0.8


def test_verifier_flags_conflicting_doi_with_low_title_overlap() -> None:
    text = (
        "Macroeconomic Inflation Dynamics in Post-War European Bond Markets\n"
        "Journal of Monetary History\n"
        "DOI: 10.1016/j.jmh.2024.100555\n"
        "Abstract\n"
        "This empirical study examines sovereign debt yields, central bank discount rates, "
        "and fiscal consolidation episodes across twelve European economies between 1950 "
        "and 1990 using panel vector autoregression estimators.\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "mismatch"
    assert res["detected_doi"] == "10.1016/j.jmh.2024.100555"
    assert res["title_coverage"] < 0.45
    assert res["title_jaccard"] < 0.30


def test_verifier_flags_conflicting_arxiv_with_low_title_overlap() -> None:
    text = (
        "Gravitational Wave Ringdown Modes of Kerr Black Holes\n"
        "arXiv:2409.99999v2\n"
        "Abstract\n"
        "We compute quasinormal mode overtones for rapidly spinning astrophysical black "
        "holes using numerical relativity waveforms from eccentric binary mergers and "
        "compare against perturbative Teukolsky calculations.\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "mismatch"
    assert res["detected_arxiv_id"] == "2409.99999"


def test_verifier_flags_low_title_overlap_without_author_or_identifier() -> None:
    text = (
        "Soil Nitrogen Cycling in Boreal Conifer Forests\n"
        "Maria Lindqvist, Henrik Berg\n"
        "Abstract\n"
        "Field lysimeter measurements across northern spruce stands show pronounced "
        "seasonal pulses of dissolved organic nitrogen following spring snowmelt events "
        "and warming-induced microbial mineralization across organic humus horizons.\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "mismatch"
    assert res["title_coverage"] < 0.30
    assert res["title_jaccard"] < 0.18


def test_verifier_keeps_short_title_overlap_if_author_matches() -> None:
    text = (
        "Supplementary Methods and Extended Benchmarks\n"
        "Ada Lovelace and colleagues\n"
        "Abstract\n"
        "This supplementary document reports extended hyperparameter ablations, runtime "
        "profiles, and raw benchmark tables supporting our main manuscript on structural "
        "generative modeling across diverse synthetic evaluation cohorts.\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "matched"


def test_verifier_flags_html_and_paywall_stubs() -> None:
    html_stub = (
        "<!DOCTYPE html><html><head><title>Sign in</title></head>"
        "<body>Please enable JavaScript and sign in to access this article.</body></html>"
    )
    res_html = verify_fulltext_metadata_match(_sample_work(), text=html_stub)
    assert res_html["status"] == "mismatch"

    res_html_bytes = verify_fulltext_metadata_match(
        _sample_work(), pdf_bytes=html_stub.encode("utf-8")
    )
    assert res_html_bytes["status"] == "mismatch"

    paywall_stub = (
        "Access through your institution. Institutional login required. "
        "Purchase this article or sign in to access the full PDF content. "
        "Enable JavaScript to continue through Cloudflare verification."
    )
    res_paywall = verify_fulltext_metadata_match(_sample_work(), text=paywall_stub)
    assert res_paywall["status"] == "mismatch"


def test_verifier_marks_short_or_scanned_text_unverified() -> None:
    res_short = verify_fulltext_metadata_match(_sample_work(), text="Scanned page 1 only.")
    assert res_short["status"] == "unverified"
    assert res_short["readable_chars"] < 250

    res_empty = verify_fulltext_metadata_match(_sample_work(), text=None, pdf_bytes=b"%PDF-1.4")
    assert res_empty["status"] == "unverified"
    assert res_empty["readable_chars"] == 0

    binary_stub = b"%PDF-1.7\n" + (b"1 0 obj << /Type /Catalog /Pages 2 0 R >>\n" * 40)
    res_binary = verify_fulltext_metadata_match(_sample_work(), text=None, pdf_bytes=binary_stub)
    assert res_binary["status"] == "unverified"
    assert res_binary["readable_chars"] == 0


def test_verifier_ignores_doi_and_arxiv_after_references_heading() -> None:
    text = (
        "Equivariant Flow Matching for De Novo Protein Backbone Generation\n"
        "Abstract\n"
        "We present an equivariant flow matching architecture for de novo protein "
        "backbone generation that improves structural fidelity across diverse folds.\n"
        "\nReferences\n"
        "1. Other Paper. DOI: 10.9999/unrelated.2020.0001 arXiv:2001.00001\n"
    )
    res = verify_fulltext_metadata_match(_sample_work(), text=text)
    assert res["status"] == "matched"
    assert res["detected_doi"] is None
    assert res["detected_arxiv_id"] is None


def test_cascade_records_match_non_fatally() -> None:
    work = _sample_work()
    text = (
        "Equivariant Flow Matching for De Novo Protein Backbone Generation\n"
        "DOI: 10.1101/2025.01.10.123456\n"
        "Abstract\n"
        "We present an equivariant flow matching architecture for de novo protein "
        "backbone generation that improves structural fidelity and sampling efficiency "
        "across diverse SCOPe folds without relying on expensive iterative diffusion steps.\n"
    )
    provider = MagicMock()
    provider.name = "fake"
    provider.fetch.return_value = FullTextResult(
        source="epmc_xml", text=text, storage_path="works/work-1/fulltext.md"
    )

    repo = MagicMock()
    cascade = FullTextCascade([provider])
    result = cascade.fetch(work, repo)
    assert result.source == "epmc_xml"
    repo.record_work_fulltext_match.assert_called_once()
    call_work_id, call_match = repo.record_work_fulltext_match.call_args.args
    assert call_work_id == "work-1"
    assert call_match["status"] == "matched"

    # Repo raising on record_work_fulltext_match must not fail cascade.fetch
    repo.record_work_fulltext_match.side_effect = RuntimeError("db blip")
    result2 = cascade.fetch(work, repo)
    assert result2.source == "epmc_xml"


def test_repo_record_work_fulltext_match_merges_existing_metadata() -> None:
    work_row = {"id": "work-1", "metadata": {"existing_key": "keep-me"}}
    updated_payloads: list[dict[str, Any]] = []

    class _FakeTable:
        def select(self, _cols: str) -> _FakeTable:
            return self

        def eq(self, _col: str, _val: Any) -> _FakeTable:
            return self

        def limit(self, _n: int) -> _FakeTable:
            return self

        def update(self, payload: dict[str, Any]) -> _FakeTable:
            updated_payloads.append(payload)
            return self

        def execute(self) -> Any:
            return SimpleNamespace(data=[work_row])

    fake_client = MagicMock()
    fake_client.table.return_value = _FakeTable()
    settings = SimpleNamespace(
        supabase_url="https://example.supabase.co",
        supabase_service_role_key="test-key",
    )
    repo = SkimRepository(settings, client=fake_client)  # type: ignore[arg-type]
    match = {"status": "mismatch", "reason": "Wrong paper"}
    repo.record_work_fulltext_match("work-1", match)
    assert len(updated_payloads) == 1
    assert updated_payloads[0]["metadata"] == {
        "existing_key": "keep-me",
        "fulltext_match": match,
    }
