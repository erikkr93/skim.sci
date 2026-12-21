"""Unit tests for Solution #1: Bibsam/TDM institutional full-text fetching and CLI."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any
from unittest.mock import patch

import httpx

from app import cli
from app.db import SkimRepository
from app.fulltext.cascade import FullTextCascade, build_default_cascade
from app.fulltext.providers import (
    BibsamInstitutionalProvider,
    BioRxivPreprintProvider,
    EuropePmcXmlProvider,
    _normalize_doi,
    parse_elsevier_xml_to_markdown,
    parse_jats_xml_to_markdown,
)
from app.models import FullTextResult
from app.pipelines.analysis import sync_missing_fulltexts
from app.sources.preprints import normalize_epmc_item

SAMPLE_PDF = b"%PDF-1.7\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n"
LONG_BODY = "This paragraph presents detailed experimental results and mechanistic analysis. " * 18

ELSEVIER_FULL_XML = f"""<?xml version="1.0" encoding="UTF-8"?>
<full-text-retrieval-response xmlns="http://www.elsevier.com/xml/svapi/article/dtd"
    xmlns:ce="http://www.elsevier.com/xml/common/dtd"
    xmlns:dc="http://purl.org/dc/elements/1.1/">
  <coredata>
    <dc:title>Deep Institutional Retrieval</dc:title>
    <dc:description>Short abstract description.</dc:description>
  </coredata>
  <originalText>
    <doc>
      <serial-item>
        <article>
          <body>
            <ce:sections>
              <ce:section id="s1">
                <ce:section-title>Introduction</ce:section-title>
                <ce:para>{LONG_BODY}</ce:para>
              </ce:section>
              <ce:section id="s2">
                <ce:section-title>References</ce:section-title>
                <ce:para>Should be skipped.</ce:para>
              </ce:section>
            </ce:sections>
          </body>
        </article>
      </serial-item>
    </doc>
  </originalText>
</full-text-retrieval-response>
"""

ELSEVIER_META_ABS_XML = f"""<?xml version="1.0" encoding="UTF-8"?>
<full-text-retrieval-response xmlns="http://www.elsevier.com/xml/svapi/article/dtd"
    xmlns:dc="http://purl.org/dc/elements/1.1/">
  <coredata>
    <dc:title>Abstract Only Response Title</dc:title>
    <dc:description>{"Long abstract text that must not pass as full body. " * 30}</dc:description>
  </coredata>
</full-text-retrieval-response>
"""

ELSEVIER_RAWTEXT_XML = f"""<?xml version="1.0" encoding="UTF-8"?>
<full-text-retrieval-response xmlns="http://www.elsevier.com/xml/svapi/article/dtd"
    xmlns:dc="http://purl.org/dc/elements/1.1/">
  <coredata>
    <dc:title>Rawtext Fallback Paper</dc:title>
    <dc:description>Brief abstract.</dc:description>
  </coredata>
  <originalText>
    <rawtext>{LONG_BODY}</rawtext>
  </originalText>
</full-text-retrieval-response>
"""

JATS_XML = f"""<?xml version="1.0" encoding="UTF-8"?>
<article>
  <front>
    <article-meta>
      <title-group><article-title>Springer JATS Article</article-title></title-group>
      <abstract><p>Concise JATS abstract.</p></abstract>
    </article-meta>
  </front>
  <body>
    <sec>
      <title>Results</title>
      <p>{LONG_BODY}</p>
    </sec>
  </body>
</article>
"""


def _make_settings(**overrides: Any) -> Any:
    defaults = {
        "supabase_url": "https://example.supabase.co",
        "supabase_service_role_key": "test-service-key",
        "gemini_api_key": "test-gemini-key",
        "gemini_triage_model": "gemini-2.5-flash",
        "gemini_analysis_model": "gemini-2.5-flash",
        "gemini_embedding_model": "gemini-embedding-001",
        "embedding_dimensions": 768,
        "unpaywall_email": "researcher@chalmers.se",
        "backend_api_secret": "top-secret",
        "bibsam_enabled": False,
        "bibsam_proxy_url": None,
        "elsevier_api_key": "els-key",
        "elsevier_inst_token": "els-inst",
        "wiley_tdm_token": "wiley-tok",
        "springer_api_key": "spr-key",
    }
    defaults.update(overrides)
    return SimpleNamespace(**defaults)


def test_normalize_doi_variants() -> None:
    assert _normalize_doi("https://doi.org/10.1016/j.cell.2025.01.001") == (
        "10.1016/j.cell.2025.01.001"
    )
    assert _normalize_doi("http://dx.doi.org/10.1002/anie.202500001") == (
        "10.1002/anie.202500001"
    )
    assert _normalize_doi("doi: 10.1038/s41586-025-00001-1  ") == "10.1038/s41586-025-00001-1"
    assert _normalize_doi("   ") is None
    assert _normalize_doi(None) is None


def test_provider_disabled_and_missing_doi_and_no_proxy_required() -> None:
    def fail_handler(request: httpx.Request) -> httpx.Response:
        raise AssertionError(f"Unexpected request: {request.url}")

    with httpx.Client(transport=httpx.MockTransport(fail_handler)) as client:
        disabled = BibsamInstitutionalProvider(
            enabled=False,
            elsevier_api_key="els-key",
            client=client,
        )
        assert disabled.fetch({"id": "w1", "doi": "10.1016/j.test.2025.1"}, None) is None

        enabled_no_doi = BibsamInstitutionalProvider(
            enabled=True,
            elsevier_api_key="els-key",
            client=client,
        )
        assert enabled_no_doi.fetch({"id": "w2", "doi": None}, None) is None

    # Enabled without proxy_url MUST still attempt fetching.
    seen_urls: list[str] = []

    def ok_handler(request: httpx.Request) -> httpx.Response:
        seen_urls.append(str(request.url))
        return httpx.Response(200, headers={"content-type": "application/pdf"}, content=SAMPLE_PDF)

    with httpx.Client(transport=httpx.MockTransport(ok_handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            proxy_url=None,
            elsevier_api_key="els-key",
            client=client,
        )
        result = provider.fetch({"id": "w3", "doi": "10.1016/j.test.2025.1"}, None)

    assert result is not None
    assert result.source == "bibsam_institutional"
    assert result.pdf_bytes == SAMPLE_PDF
    assert seen_urls


def test_elsevier_tdm_pdf_success() -> None:
    captured: list[httpx.Request] = []

    def handler(request: httpx.Request) -> httpx.Response:
        captured.append(request)
        assert request.headers["X-ELS-APIKey"] == "els-key"
        assert request.headers["X-ELS-Insttoken"] == "els-inst"
        assert request.headers["Accept"] == "application/pdf"
        assert "10.1016%2Fj.cell.2025.01.001" in str(request.url)
        assert request.url.params["httpAccept"] == "application/pdf"
        assert request.url.params["view"] == "FULL"
        return httpx.Response(200, headers={"content-type": "application/pdf"}, content=SAMPLE_PDF)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            elsevier_api_key="els-key",
            elsevier_inst_token="els-inst",
            client=client,
        )
        result = provider.fetch(
            {"id": "w-els-pdf", "doi": "https://doi.org/10.1016/j.cell.2025.01.001"},
            None,
        )

    assert result is not None
    assert result.source == "bibsam_institutional"
    assert result.pdf_bytes == SAMPLE_PDF
    assert result.mime_type == "application/pdf"
    assert len(captured) == 1


def test_elsevier_tdm_xml_full_body_success() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.params.get("httpAccept") == "application/pdf":
            return httpx.Response(406, text="Not acceptable")
        if request.url.params.get("httpAccept") == "text/xml":
            assert request.headers["Accept"] == "text/xml"
            assert request.headers["X-ELS-APIKey"] == "els-key"
            return httpx.Response(
                200,
                headers={"content-type": "text/xml; charset=utf-8"},
                text=ELSEVIER_FULL_XML,
            )
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            elsevier_api_key="els-key",
            client=client,
        )
        result = provider.fetch({"id": "w-els-xml", "doi": "10.1016/j.cell.2025.01.002"}, None)

    assert result is not None
    assert result.source == "bibsam_institutional"
    assert result.mime_type == "text/markdown"
    assert result.text is not None
    assert "# Deep Institutional Retrieval" in result.text
    assert "## Abstract" in result.text
    assert "## Introduction" in result.text
    assert "Should be skipped." not in result.text


def test_elsevier_meta_abs_rejected_and_rawtext_and_jats_supported() -> None:
    assert parse_elsevier_xml_to_markdown(ELSEVIER_META_ABS_XML) == ""
    assert "Rawtext Fallback Paper" in parse_elsevier_xml_to_markdown(ELSEVIER_RAWTEXT_XML)
    assert "# Springer JATS Article" in parse_elsevier_xml_to_markdown(JATS_XML)

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.elsevier.com":
            if request.url.params.get("httpAccept") == "application/pdf":
                return httpx.Response(403, text="Forbidden")
            return httpx.Response(
                200, headers={"content-type": "text/xml"}, text=ELSEVIER_META_ABS_XML
            )
        if request.url.host == "api.crossref.org":
            return httpx.Response(200, json={"message": {"link": []}})
        if request.url.host == "doi.org":
            return httpx.Response(200, headers={"content-type": "text/html"}, text="<html>pay</html>")
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            elsevier_api_key="els-key",
            client=client,
        )
        result = provider.fetch({"id": "w-els-meta", "doi": "10.1016/j.cell.2025.01.003"}, None)

    assert result is None


def test_wiley_tdm_pdf_encoded_doi_and_token() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        assert request.url.host == "api.wiley.com"
        assert request.url.raw_path.endswith(b"/articles/10.1002%2Fanie.202500042")
        assert request.headers["Wiley-TDM-Client-Token"] == "wiley-tok"
        assert request.headers["Accept"] == "application/pdf"
        return httpx.Response(200, headers={"content-type": "application/pdf"}, content=SAMPLE_PDF)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            wiley_tdm_token="wiley-tok",
            client=client,
        )
        result = provider.fetch({"id": "w-wiley", "doi": "10.1002/anie.202500042"}, None)

    assert result is not None
    assert result.source == "bibsam_institutional"
    assert result.pdf_bytes == SAMPLE_PDF


def test_springer_jats_xml_and_campus_ip_pdfs() -> None:
    def jats_handler(request: httpx.Request) -> httpx.Response:
        assert request.url.host == "api.springernature.com"
        assert request.url.path == "/openaccess/jats"
        assert request.url.params["q"] == "doi:10.1007/s00216-025-0001-x"
        assert request.url.params["api_key"] == "spr-key"
        return httpx.Response(200, headers={"content-type": "application/xml"}, text=JATS_XML)

    with httpx.Client(transport=httpx.MockTransport(jats_handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            springer_api_key="spr-key",
            client=client,
        )
        result = provider.fetch({"id": "w-spr-xml", "doi": "10.1007/s00216-025-0001-x"}, None)

    assert result is not None
    assert result.source == "bibsam_institutional"
    assert result.mime_type == "text/markdown"
    assert "# Springer JATS Article" in (result.text or "")

    # Campus-IP direct PDF for Nature (10.1038/) and Springer (10.1007/)
    requested_pdf_urls: list[str] = []

    def pdf_handler(request: httpx.Request) -> httpx.Response:
        requested_pdf_urls.append(str(request.url))
        if request.url.host in {"www.nature.com", "link.springer.com"}:
            return httpx.Response(
                200, headers={"content-type": "application/pdf"}, content=SAMPLE_PDF
            )
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(pdf_handler)) as client:
        provider = BibsamInstitutionalProvider(enabled=True, client=client)
        nat = provider.fetch({"id": "w-nat", "doi": "10.1038/s41586-025-01234-5"}, None)
        spr = provider.fetch({"id": "w-spr", "doi": "10.1007/s00216-025-0002-y"}, None)

    assert nat is not None and nat.pdf_bytes == SAMPLE_PDF
    assert spr is not None and spr.pdf_bytes == SAMPLE_PDF
    assert "https://www.nature.com/articles/s41586-025-01234-5.pdf" in requested_pdf_urls
    assert "https://link.springer.com/content/pdf/10.1007/s00216-025-0002-y.pdf" in requested_pdf_urls


def test_crossref_tdm_link_and_paywall_skip() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.crossref.org":
            return httpx.Response(
                200,
                json={
                    "message": {
                        "link": [
                            {
                                "URL": "https://publisher.example/blocked.pdf",
                                "content-type": "application/pdf",
                                "intended-application": "text-mining",
                            },
                            {
                                "URL": "https://publisher.example/paywall.html",
                                "content-type": "unspecified",
                                "intended-application": "text-mining",
                            },
                            {
                                "URL": "https://publisher.example/full.pdf",
                                "content-type": "application/pdf",
                                "intended-application": "similarity-checking",
                            },
                        ]
                    }
                },
            )
        if request.url.path == "/blocked.pdf":
            return httpx.Response(403, text="Forbidden")
        if request.url.path == "/paywall.html":
            return httpx.Response(
                200,
                headers={"content-type": "text/html"},
                text="<!DOCTYPE html><html>Sign in</html>",
            )
        if request.url.path == "/full.pdf":
            return httpx.Response(
                200,
                headers={"content-type": "application/pdf"},
                content=SAMPLE_PDF,
            )
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = BibsamInstitutionalProvider(enabled=True, client=client)
        result = provider.fetch({"id": "w-cr", "doi": "10.1093/bioinformatics/btae001"}, None)

    assert result is not None
    assert result.source == "bibsam_institutional"
    assert result.pdf_bytes == SAMPLE_PDF

    # HTML paywall on both CrossRef and direct DOI returns None cleanly.
    def paywall_handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.crossref.org":
            return httpx.Response(200, json={"message": {"link": []}})
        return httpx.Response(
            200,
            headers={"content-type": "text/html"},
            text="<html><body>Cloudflare challenge</body></html>",
        )

    with httpx.Client(transport=httpx.MockTransport(paywall_handler)) as client:
        provider = BibsamInstitutionalProvider(enabled=True, client=client)
        assert provider.fetch({"id": "w-pw", "doi": "10.1093/bioinformatics/btae999"}, None) is None


def test_credentials_not_forwarded_on_third_party_redirects() -> None:
    seen: list[tuple[str, dict[str, str], dict[str, str]]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        lower_headers = {k.lower(): v for k, v in request.headers.items()}
        seen.append((str(request.url), lower_headers, dict(request.url.params)))
        if request.url.host == "api.elsevier.com":
            return httpx.Response(
                302, headers={"location": "https://cdn.thirdparty.example/paper.pdf"}
            )
        if request.url.host == "api.wiley.com":
            return httpx.Response(
                302, headers={"location": "https://cdn.thirdparty.example/wiley.pdf"}
            )
        if request.url.host == "api.springernature.com":
            return httpx.Response(
                302,
                headers={"location": "https://cdn.thirdparty.example/springer.xml?api_key=spr-key"},
            )
        if request.url.host == "cdn.thirdparty.example":
            if request.url.path.endswith(".xml"):
                return httpx.Response(200, headers={"content-type": "text/xml"}, text=JATS_XML)
            return httpx.Response(
                200, headers={"content-type": "application/pdf"}, content=SAMPLE_PDF
            )
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = BibsamInstitutionalProvider(
            enabled=True,
            elsevier_api_key="els-key",
            elsevier_inst_token="els-inst",
            wiley_tdm_token="wiley-tok",
            springer_api_key="spr-key",
            client=client,
        )
        els_res = provider.fetch({"id": "w1", "doi": "10.1016/j.redir.1"}, None)
        wil_res = provider.fetch({"id": "w2", "doi": "10.1002/redir.2"}, None)
        spr_res = provider.fetch({"id": "w3", "doi": "10.1007/redir.3"}, None)

    assert els_res is not None and els_res.pdf_bytes == SAMPLE_PDF
    assert wil_res is not None and wil_res.pdf_bytes == SAMPLE_PDF
    assert spr_res is not None and "# Springer JATS Article" in (spr_res.text or "")

    for url, hdrs, params in seen:
        if "api.elsevier.com" in url:
            assert hdrs["x-els-apikey"] == "els-key"
            assert hdrs["x-els-insttoken"] == "els-inst"
        elif "api.wiley.com" in url:
            assert hdrs["wiley-tdm-client-token"] == "wiley-tok"
        elif "api.springernature.com" in url:
            assert params["api_key"] == "spr-key"
        elif "cdn.thirdparty.example" in url:
            assert "x-els-apikey" not in hdrs
            assert "x-els-insttoken" not in hdrs
            assert "wiley-tdm-client-token" not in hdrs
            assert "api_key" not in params


def test_build_default_cascade_force_bibsam() -> None:
    settings = _make_settings(bibsam_enabled=False)
    default_cascade = build_default_cascade(settings)
    forced_cascade = build_default_cascade(settings, force_bibsam=True)

    default_bibsam = default_cascade.providers[-1]
    forced_bibsam = forced_cascade.providers[-1]
    assert isinstance(default_bibsam, BibsamInstitutionalProvider)
    assert isinstance(forced_bibsam, BibsamInstitutionalProvider)
    assert default_bibsam.enabled is False
    assert forced_bibsam.enabled is True
    assert forced_bibsam.elsevier_api_key == "els-key"
    assert forced_bibsam.elsevier_inst_token == "els-inst"
    assert forced_bibsam.wiley_tdm_token == "wiley-tok"
    assert forced_bibsam.springer_api_key == "spr-key"


class _FakeQuery:
    def __init__(self, rows: list[dict[str, Any]]) -> None:
        self._rows = list(rows)

    def select(self, *_args: Any, **_kwargs: Any) -> _FakeQuery:
        return self

    def eq(self, column: str, value: Any) -> _FakeQuery:
        self._rows = [r for r in self._rows if r.get(column) == value]
        return self

    def execute(self) -> SimpleNamespace:
        return SimpleNamespace(data=list(self._rows))


class _FakeSupabaseClient:
    def __init__(self, rows: list[dict[str, Any]]) -> None:
        self._rows = rows

    def table(self, name: str) -> _FakeQuery:
        assert name == "area_candidates"
        return _FakeQuery(self._rows)


def test_list_included_missing_fulltext_dedup_priority_and_force() -> None:
    rows = [
        {
            "area_id": "a1",
            "work_id": "w-has-ft",
            "decision": "included",
            "priority": 1,
            "is_seed": True,
            "works": {
                "id": "w-has-ft",
                "fulltext_source": "oa_pdf",
                "fulltext_storage_path": "works/w-has-ft/paper.pdf",
            },
        },
        {
            "area_id": "a1",
            "work_id": "w-p2",
            "decision": "included",
            "priority": 2,
            "is_seed": False,
            "works": {"id": "w-p2", "fulltext_source": "none", "fulltext_storage_path": None},
        },
        {
            "area_id": "a1",
            "work_id": "w-seed",
            "decision": "included",
            "priority": 1,
            "is_seed": True,
            "works": {"id": "w-seed", "fulltext_source": None, "fulltext_storage_path": None},
        },
        {
            "area_id": "a2",
            "work_id": "w-seed",
            "decision": "included",
            "priority": 2,
            "is_seed": False,
            "works": {"id": "w-seed", "fulltext_source": None, "fulltext_storage_path": None},
        },
        {
            "area_id": "a1",
            "work_id": "w-excl",
            "decision": "excluded",
            "priority": 1,
            "is_seed": True,
            "works": {"id": "w-excl", "fulltext_source": "none", "fulltext_storage_path": None},
        },
    ]
    repo = SkimRepository(_make_settings(), client=_FakeSupabaseClient(rows))

    missing = repo.list_included_missing_fulltext(limit=10)
    assert [item["work_id"] for item in missing] == ["w-seed", "w-p2"]
    assert missing[0]["area_ids"] == ["a1", "a2"]
    assert missing[1]["area_ids"] == ["a1"]

    forced = repo.list_included_missing_fulltext(work_id="w-has-ft", limit=10)
    assert [item["work_id"] for item in forced] == ["w-has-ft"]


class _StubProvider:
    name = "bibsam_institutional"

    def __init__(self, mapping: dict[str, FullTextResult | None]) -> None:
        self._mapping = mapping

    def fetch(self, work: dict[str, Any], _repo: Any) -> FullTextResult | None:
        return self._mapping.get(str(work.get("id")))


class _SyncRepo:
    def __init__(self, items: list[dict[str, Any]]) -> None:
        self.items = items
        self.uploaded: list[tuple[str, bytes, str]] = []
        self.work_updates: list[tuple[str, str, str | None]] = []
        self.analysis_upserts: list[tuple[str, str, dict[str, Any]]] = []

    def list_included_missing_fulltext(
        self,
        area_id: str | None = None,
        work_id: str | None = None,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        del area_id, work_id
        return self.items[:limit]

    def upload_fulltext(self, storage_path: str, content: bytes, content_type: str) -> str:
        self.uploaded.append((storage_path, content, content_type))
        return storage_path

    def update_work_fulltext(
        self, work_id: str, fulltext_source: str, storage_path: str | None
    ) -> None:
        self.work_updates.append((work_id, fulltext_source, storage_path))

    def upsert_paper_analysis(
        self, area_id: str, work_id: str, payload: dict[str, Any]
    ) -> dict[str, Any]:
        self.analysis_upserts.append((area_id, work_id, payload))
        return {**payload, "area_id": area_id, "work_id": work_id}


def test_sync_missing_fulltexts_and_cli_fetch_fulltext(capsys: Any) -> None:
    items = [
        {
            "work_id": "w1",
            "area_ids": ["a1", "a2"],
            "work": {"id": "w1", "doi": "10.1016/j.one"},
        },
        {
            "work_id": "w2",
            "area_ids": ["a1"],
            "work": {"id": "w2", "doi": "10.1016/j.two"},
        },
    ]
    repo = _SyncRepo(items)
    cascade = FullTextCascade(
        [
            _StubProvider(
                {
                    "w1": FullTextResult(
                        source="bibsam_institutional",
                        pdf_bytes=SAMPLE_PDF,
                        mime_type="application/pdf",
                    ),
                    "w2": None,
                }
            )
        ]
    )

    results = sync_missing_fulltexts(repo=repo, cascade=cascade, queue_reanalysis=True)
    assert len(results) == 2
    assert results[0]["status"] == "fetched"
    assert results[0]["fulltext_source"] == "bibsam_institutional"
    assert results[0]["reanalysis_queued"] is True
    assert results[0]["queued_area_ids"] == ["a1", "a2"]
    assert results[1]["status"] == "skipped"
    assert repo.analysis_upserts == [
        ("a1", "w1", {"status": "queued", "error_message": None}),
        ("a2", "w1", {"status": "queued", "error_message": None}),
    ]

    # CLI test: skips GeminiClient, forces bibsam, emits JSON summary.
    repo2 = _SyncRepo(items)
    with (
        patch("app.config.get_settings", return_value=_make_settings()),
        patch("app.db.SkimRepository", return_value=repo2),
        patch("app.gemini_client.GeminiClient", side_effect=AssertionError("should not init")),
        patch("app.fulltext.cascade.build_default_cascade", return_value=cascade) as mock_build,
    ):
        exit_code = cli.main(["fetch-fulltext", "--area-id", "a1", "--limit", "5", "--no-queue-reanalysis"])

    assert exit_code == 0
    mock_build.assert_called_once()
    assert mock_build.call_args.kwargs.get("force_bibsam") is True
    assert repo2.analysis_upserts == []
    payload = json.loads(capsys.readouterr().out)
    assert payload["command"] == "fetch-fulltext"
    assert payload["status"] == "ok"
    assert payload["processed"] == 2
    assert payload["fetched"] == 1
    assert payload["skipped"] == 1


def test_parse_jats_xml_rejects_metadata_only_and_supports_book_body() -> None:
    metadata_only = (
        "<article><front><article-meta><title-group>"
        "<article-title>Only Metadata</article-title></title-group>"
        "<abstract><p>Just an abstract with no body element.</p></abstract>"
        "</article-meta></front></article>"
    )
    assert parse_jats_xml_to_markdown(metadata_only) == ""

    book_xml = (
        "<book-part><book-part-meta><title-group>"
        "<title>Preprint Book Format</title></title-group></book-part-meta>"
        "<book-body><sec><title>Results</title>"
        "<p>Substantive preprint results extracted from book-body.</p>"
        "</sec></book-body></book-part>"
    )
    md = parse_jats_xml_to_markdown(book_xml)
    assert "# Preprint Book Format" in md
    assert "## Results" in md
    assert "Substantive preprint results extracted from book-body." in md


def test_normalize_epmc_item_preserves_ppr_id_and_has_fulltext_flag() -> None:
    work = normalize_epmc_item(
        {
            "id": "PPR912345",
            "source": "PPR",
            "title": "Sample bioRxiv Preprint",
            "doi": "10.1101/2024.08.27.609848",
            "pmcid": None,
            "inEPMC": "Y",
            "isOpenAccess": "Y",
        }
    )
    assert work is not None
    assert work.metadata["epmc_id"] == "PPR912345"
    assert work.metadata["has_fulltext_xml"] is True


def test_epmc_provider_resolves_ppr_preprints_and_book_xml_fallback() -> None:
    book_xml = (
        "<book-part><book-part-meta><title-group>"
        "<title>bioRxiv Preprint via PPR</title></title-group></book-part-meta>"
        "<book-body><sec><title>Introduction</title>"
        "<p>Full preprint content hosted by Europe PMC.</p>"
        "</sec></book-body></book-part>"
    )

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/search"):
            query = request.url.params.get("query", "")
            if "10.1101/2024.08.27.609848" in query:
                return httpx.Response(
                    200,
                    json={
                        "resultList": {
                            "result": [{"id": "PPR912345", "source": "PPR", "pmcid": None}]
                        }
                    },
                )
            if "10.64898/2026.08.12.744350" in query:
                return httpx.Response(
                    200,
                    json={
                        "resultList": {
                            "result": [{"id": "PPR998877", "source": "PPR", "pmcid": None}]
                        }
                    },
                )
            return httpx.Response(200, json={"resultList": {"result": []}})
        if request.url.path.endswith("/PPR912345/fullTextXML"):
            return httpx.Response(200, text=JATS_XML)
        if request.url.path.endswith("/PPR998877/fullTextXML"):
            return httpx.Response(404)
        if request.url.path.endswith("/PPR/PPR998877/fullTextXML"):
            return httpx.Response(404)
        if request.url.path.endswith("/PPR998877/bookXML"):
            return httpx.Response(200, text=book_xml)
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        provider = EuropePmcXmlProvider(client=client)
        r1 = provider.fetch({"id": "w1", "doi": "10.1101/2024.08.27.609848"}, None)
        r2 = provider.fetch({"id": "w2", "doi": "10.64898/2026.08.12.744350"}, None)

    assert r1 is not None and r1.source == "epmc_xml"
    assert "# Springer JATS Article" in (r1.text or "")
    assert r2 is not None and r2.source == "epmc_xml"
    assert "# bioRxiv Preprint via PPR" in (r2.text or "")


def test_biorxiv_provider_jatsxml_published_doi_and_pdf_fallback() -> None:
    def jats_handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.biorxiv.org":
            return httpx.Response(
                200,
                json={
                    "collection": [
                        {
                            "version": "2",
                            "jatsxml": "https://www.biorxiv.org/content/10.64898/2026.1.full.xml",
                            "published": "NA",
                        }
                    ]
                },
            )
        if request.url.path.endswith(".xml"):
            return httpx.Response(200, text=JATS_XML)
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(jats_handler)) as client:
        res_jats = BioRxivPreprintProvider(client=client).fetch(
            {"id": "w-bx1", "doi": "10.64898/2026.1", "venue": "bioRxiv"},
            None,
        )
    assert res_jats is not None and res_jats.source == "oa_pdf"
    assert "# Springer JATS Article" in (res_jats.text or "")

    # Published journal DOI fallback via Europe PMC when jatsxml returns Cloudflare 403.
    def published_handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.biorxiv.org":
            return httpx.Response(
                200,
                json={
                    "collection": [
                        {
                            "version": "1",
                            "jatsxml": "https://www.biorxiv.org/content/10.1101/2025.1.full.xml",
                            "published": "10.1038/s41586-025-12345-6",
                        }
                    ]
                },
            )
        if request.url.path.endswith(".xml"):
            return httpx.Response(403, text="<html>Just a moment...</html>")
        if request.url.host == "www.ebi.ac.uk" and request.url.path.endswith("/search"):
            return httpx.Response(
                200,
                json={"resultList": {"result": [{"pmcid": "PMC7654321"}]}},
            )
        if request.url.host == "www.ebi.ac.uk" and request.url.path.endswith("/PMC7654321/fullTextXML"):
            return httpx.Response(200, text=JATS_XML)
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(published_handler)) as client:
        res_pub = BioRxivPreprintProvider(client=client).fetch(
            {"id": "w-bx2", "doi": "10.1101/2025.1", "venue": "bioRxiv"},
            None,
        )
    assert res_pub is not None and res_pub.source == "epmc_xml"

    # Versioned PDF fallback when no jatsxml and not published yet.
    def pdf_handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.biorxiv.org":
            return httpx.Response(
                200,
                json={"collection": [{"version": "3", "jatsxml": None, "published": "NA"}]},
            )
        if str(request.url) == "https://www.biorxiv.org/content/10.1101/2025.2v3.full.pdf":
            return httpx.Response(200, content=SAMPLE_PDF)
        return httpx.Response(404)

    with httpx.Client(transport=httpx.MockTransport(pdf_handler)) as client:
        res_pdf = BioRxivPreprintProvider(client=client).fetch(
            {"id": "w-bx3", "doi": "10.1101/2025.2", "venue": "bioRxiv"},
            None,
        )
    assert res_pdf is not None and res_pdf.source == "oa_pdf"
    assert res_pdf.pdf_bytes == SAMPLE_PDF

    # Cloudflare 403 HTML on PDF returns None cleanly.
    def blocked_handler(request: httpx.Request) -> httpx.Response:
        if request.url.host == "api.biorxiv.org":
            return httpx.Response(
                200,
                json={"collection": [{"version": "1", "jatsxml": None, "published": "NA"}]},
            )
        return httpx.Response(
            403, headers={"content-type": "text/html"}, text="<html>Cloudflare</html>"
        )

    with httpx.Client(transport=httpx.MockTransport(blocked_handler)) as client:
        assert (
            BioRxivPreprintProvider(client=client).fetch(
                {"id": "w-bx4", "doi": "10.1101/2025.3", "venue": "bioRxiv"},
                None,
            )
            is None
        )
