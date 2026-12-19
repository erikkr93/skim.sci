"""Abstract interface and shared PDF helpers for full-text acquisition."""

from __future__ import annotations

import logging
from abc import ABC, abstractmethod
from typing import Any

from app.models import FullTextResult

logger = logging.getLogger(__name__)

PDF_MAGIC = b"%PDF"
MAX_PDF_BYTES = 25 * 1024 * 1024
MAX_UPLOAD_PDF_BYTES = 50 * 1024 * 1024

VALID_FULLTEXT_SOURCES = frozenset(
    {
        "epmc_xml",
        "arxiv_src",
        "oa_pdf",
        "manual_upload",
        "bibsam_institutional",
    }
)


def is_valid_pdf(data: bytes) -> bool:
    """Return True when raw bytes begin with the PDF magic header."""
    return len(data) >= len(PDF_MAGIC) and data.startswith(PDF_MAGIC)


def extract_pdf_markdown(pdf_bytes: bytes) -> str | None:
    """Extract Markdown text from PDF bytes using pymupdf4llm when installed.

    Returns None when pymupdf4llm/PyMuPDF is unavailable or extraction fails,
    allowing downstream Gemini analysis to fall back to native PDF bytes.
    """
    try:
        import pymupdf4llm  # type: ignore[import-untyped]
    except ImportError:
        return None

    try:
        import pymupdf as fitz  # type: ignore[import-untyped]
    except ImportError:
        try:
            import fitz  # type: ignore[import-untyped]
        except ImportError:
            return None

    doc = None
    try:
        doc = fitz.open(stream=pdf_bytes, filetype="pdf")
        markdown = pymupdf4llm.to_markdown(doc)
        if isinstance(markdown, str):
            cleaned = markdown.strip()
            return cleaned or None
        return None
    except Exception:
        logger.warning(
            "pymupdf4llm extraction failed; falling back to raw PDF bytes",
            exc_info=True,
        )
        return None
    finally:
        if doc is not None:
            doc.close()


class FullTextProvider(ABC):
    """Base class for pluggable full-text acquisition providers."""

    name: str

    @abstractmethod
    def fetch(self, work: dict[str, Any], repo: Any) -> FullTextResult | None:
        """Attempt to fetch full text for a canonical work row.

        Returns a populated FullTextResult on success, or None when this provider
        does not have full text available for the given work.
        """
