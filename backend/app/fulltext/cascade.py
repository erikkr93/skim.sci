"""Ordered full-text acquisition cascade with Storage caching."""

from __future__ import annotations

import logging
from typing import Any

from app.config import Settings
from app.fulltext.base import FullTextProvider
from app.fulltext.providers import (
    ArxivSourceProvider,
    BibsamInstitutionalProvider,
    BioRxivPreprintProvider,
    EuropePmcXmlProvider,
    OpenAccessPdfProvider,
    StorageUploadProvider,
)
from app.fulltext.verifier import verify_fulltext_metadata_match
from app.models import FullTextResult

logger = logging.getLogger(__name__)


class FullTextCascade:
    """Runs full-text providers in priority order and caches fetched blobs in Storage."""

    def __init__(self, providers: list[FullTextProvider]) -> None:
        self.providers = providers

    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult:
        """Resolve full text for a work, falling back cleanly to source='none'."""
        work_id = work.get("id")

        for provider in self.providers:
            try:
                result = provider.fetch(work, repo)
            except Exception:
                logger.warning(
                    "Full-text provider %s raised an error for work %s",
                    provider.name,
                    work_id,
                    exc_info=True,
                )
                continue

            if result is None or result.source == "none":
                continue
            if not result.text and not result.pdf_bytes:
                continue

            if not result.storage_path and work_id and repo is not None:
                result = self._cache_in_storage(str(work_id), result, repo)
            self._record_fulltext_match(work, result, repo)
            return result

        return FullTextResult(source="none")

    def _record_fulltext_match(
        self,
        work: dict[str, Any],
        result: FullTextResult,
        repo: Any,
    ) -> None:
        """Persist conservative metadata verification result when supported by repo."""
        work_id = work.get("id")
        if not work_id or repo is None:
            return
        recorder = getattr(repo, "record_work_fulltext_match", None)
        if not callable(recorder):
            return
        try:
            match = verify_fulltext_metadata_match(
                work,
                text=result.text,
                pdf_bytes=result.pdf_bytes,
            )
            recorder(str(work_id), match)
        except Exception:
            logger.warning(
                "Failed to record full-text metadata match for work %s",
                work_id,
                exc_info=True,
            )

    def _cache_in_storage(
        self,
        work_id: str,
        result: FullTextResult,
        repo: Any,
    ) -> FullTextResult:
        """Upload newly fetched full text to Supabase Storage and update work metadata."""
        if result.pdf_bytes is not None:
            storage_path = f"works/{work_id}/paper.pdf"
            content = result.pdf_bytes
            content_type = "application/pdf"
        elif result.text is not None:
            storage_path = f"works/{work_id}/fulltext.md"
            content = result.text.encode("utf-8")
            content_type = "text/markdown; charset=utf-8"
        else:
            return result

        try:
            uploaded_path = repo.upload_fulltext(storage_path, content, content_type)
            final_path = uploaded_path or storage_path
            repo.update_work_fulltext(work_id, result.source, final_path)
            return result.model_copy(update={"storage_path": final_path})
        except Exception:
            logger.warning(
                "Failed to cache %s full text in Storage for work %s; using in-memory data",
                result.source,
                work_id,
                exc_info=True,
            )
            return result


def build_default_cascade(settings: Settings, *, force_bibsam: bool = False) -> FullTextCascade:
    """Build the default full-text provider cascade."""
    return FullTextCascade(
        [
            StorageUploadProvider(),
            EuropePmcXmlProvider(),
            ArxivSourceProvider(),
            BioRxivPreprintProvider(),
            OpenAccessPdfProvider(unpaywall_email=settings.unpaywall_email),
            BibsamInstitutionalProvider(
                enabled=bool(settings.bibsam_enabled or force_bibsam),
                proxy_url=settings.bibsam_proxy_url,
                elsevier_api_key=getattr(settings, "elsevier_api_key", None),
                elsevier_inst_token=getattr(settings, "elsevier_inst_token", None),
                wiley_tdm_token=getattr(settings, "wiley_tdm_token", None),
                springer_api_key=getattr(settings, "springer_api_key", None),
                unpaywall_email=settings.unpaywall_email,
            ),
        ]
    )
