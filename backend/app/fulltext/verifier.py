"""Conservative full-text metadata verification against canonical work records."""

from __future__ import annotations

import logging
import re
import unicodedata
from datetime import UTC, datetime
from typing import Any

logger = logging.getLogger(__name__)

_HEADER_CHARS = 4000
_BODY_CHECK_CHARS = 12000
_TITLE_WINDOW_CHARS = 2500
_MIN_READABLE_CHARS = 250

_STOPWORDS = frozenset(
    {
        "a",
        "an",
        "and",
        "are",
        "as",
        "at",
        "based",
        "be",
        "between",
        "by",
        "for",
        "from",
        "in",
        "into",
        "is",
        "it",
        "its",
        "of",
        "on",
        "or",
        "our",
        "over",
        "than",
        "that",
        "the",
        "their",
        "these",
        "this",
        "through",
        "to",
        "toward",
        "towards",
        "under",
        "using",
        "via",
        "we",
        "with",
        "within",
        "without",
    }
)

_REFS_HEADING_RE = re.compile(
    r"^\s*(?:#{1,4}\s*)?(?:\d+[.)]\s*)?"
    r"(?:references|bibliography|works cited|literature cited)\s*:?\s*$",
    re.IGNORECASE | re.MULTILINE,
)
_HTML_DOC_RE = re.compile(r"<!doctype\s+html|<html[\s>]", re.IGNORECASE)
_HTML_TAG_RE = re.compile(r"<[^>]+>")
_PAYWALL_PHRASES = (
    "sign in to access",
    "institutional login",
    "log in through your institution",
    "access through your institution",
    "purchase this article",
    "buy this article",
    "rent this article",
    "subscribe to read",
    "enable javascript",
    "cloudflare",
    "checking your browser",
    "just a moment...",
    "verify you are human",
    "access denied",
    "403 forbidden",
    "404 not found",
    "page not found",
)
_PAPER_CUE_RE = re.compile(
    r"\b(?:abstract|introduction|methods|methodology|results|discussion|conclusion|materials)\b",
    re.IGNORECASE,
)

_DOI_EXPLICIT_RE = re.compile(
    r"(?:https?://(?:dx\.)?doi\.org/|doi\s*[:=]\s*)(10\.\d{4,9}/[^\s,;\"'<>\]\)]+)",
    re.IGNORECASE,
)
_DOI_BARE_RE = re.compile(r"\b(10\.\d{4,9}/[^\s,;\"'<>\]\)]+)", re.IGNORECASE)
_ARXIV_RE = re.compile(
    r"(?:arxiv\s*[:\s/]|https?://arxiv\.org/(?:abs|pdf)/)\s*"
    r"(\d{4}\.\d{4,5}(?:v\d+)?|[a-z-]+(?:\.[a-z-]+)?/\d{7}(?:v\d+)?)",
    re.IGNORECASE,
)
_ARXIV_VERSION_RE = re.compile(r"v\d+$", re.IGNORECASE)
_TOKEN_RE = re.compile(r"[a-z0-9]+")
_GENERIC_PDF_TITLES = frozenset(
    {"untitled", "microsoft word", "document", "article", "manuscript", "paper"}
)


def _utc_now_iso() -> str:
    return datetime.now(UTC).isoformat()


def _normalize_ascii(value: str) -> str:
    decomposed = unicodedata.normalize("NFKD", value)
    return decomposed.encode("ascii", "ignore").decode("ascii")


def _clean_doi(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    s = raw.strip().lower()
    if not s:
        return None
    for prefix in ("https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "doi:"):
        if s.startswith(prefix):
            s = s[len(prefix) :].strip()
    s = s.rstrip(".,;:)]}'\"")
    return s or None


def _clean_arxiv_id(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    s = raw.strip().lower()
    if not s:
        return None
    for prefix in ("https://arxiv.org/abs/", "https://arxiv.org/pdf/", "arxiv:"):
        if s.startswith(prefix):
            s = s[len(prefix) :].strip()
    s = s.removesuffix(".pdf")
    s = _ARXIV_VERSION_RE.sub("", s).strip().rstrip(".,;:)]}'\"")
    return s or None


def _tokenize_title(value: str) -> list[str]:
    norm = _normalize_ascii(value).lower()
    raw_tokens = _TOKEN_RE.findall(norm)
    content = [t for t in raw_tokens if t not in _STOPWORDS and (len(t) >= 2 or t.isdigit())]
    if content:
        return content
    return [t for t in raw_tokens if len(t) >= 2 or t.isdigit()]


def _extract_pdf_text_and_title(pdf_bytes: bytes) -> tuple[str, str | None]:
    try:
        import pymupdf as fitz
    except Exception:
        try:
            import fitz  # type: ignore[import-untyped]
        except Exception:
            logger.debug("PyMuPDF (fitz) unavailable for full-text metadata verification")
            return "", None

    try:
        with fitz.open(stream=pdf_bytes, filetype="pdf") as doc:
            pages_text: list[str] = []
            for idx in range(min(2, len(doc))):
                pages_text.append(doc[idx].get_text("text") or "")
            raw_meta = doc.metadata or {}
            meta_title = str(raw_meta.get("title") or "").strip()
            if meta_title and meta_title.lower() not in _GENERIC_PDF_TITLES:
                if meta_title.lower().endswith((".doc", ".docx", ".pdf", ".tex")):
                    meta_title = ""
            else:
                meta_title = ""
            return "\n\n".join(pages_text), (meta_title or None)
    except Exception:
        logger.debug("Failed to extract PDF text for metadata verification", exc_info=True)
        return "", None


def _strip_after_references(content: str) -> str:
    match = _REFS_HEADING_RE.search(content)
    if match:
        return content[: match.start()]
    return content


def _detect_html_or_paywall_stub(raw_head: str, readable_chars: int) -> str | None:
    if not raw_head:
        return None
    if _HTML_DOC_RE.search(raw_head):
        return "HTML landing page detected instead of paper full text."

    lowered = raw_head.lower()
    phrase_hits = [phrase for phrase in _PAYWALL_PHRASES if phrase in lowered]
    if not phrase_hits:
        return None

    has_paper_cues = len(_PAPER_CUE_RE.findall(raw_head)) >= 2
    if readable_chars < 4000 and (not has_paper_cues or len(phrase_hits) >= 2):
        return f"Paywall or landing stub detected ({phrase_hits[0]})."
    if len(phrase_hits) >= 2 and not has_paper_cues:
        return f"Paywall or landing stub detected ({phrase_hits[0]})."
    return None


def _extract_primary_doi(header_text: str) -> str | None:
    match = _DOI_EXPLICIT_RE.search(header_text)
    if match:
        return _clean_doi(match.group(1))
    match = _DOI_BARE_RE.search(header_text)
    if match:
        return _clean_doi(match.group(1))
    return None


def _extract_primary_arxiv_id(header_text: str) -> str | None:
    match = _ARXIV_RE.search(header_text)
    if match:
        return _clean_arxiv_id(match.group(1))
    return None


def _extract_first_author_last_name(work: dict[str, Any]) -> str | None:
    authors = work.get("authors")
    if not isinstance(authors, list) or not authors:
        return None
    first = authors[0]
    if isinstance(first, dict):
        name = str(first.get("name") or "").strip()
    elif isinstance(first, str):
        name = first.strip()
    else:
        return None
    if not name:
        return None
    if "," in name:
        last = name.split(",", 1)[0].strip()
    else:
        parts = name.split()
        last = parts[-1].strip() if parts else ""
    last_norm = _normalize_ascii(last).lower()
    last_tokens = _TOKEN_RE.findall(last_norm)
    if not last_tokens:
        return None
    candidate = last_tokens[-1]
    return candidate if len(candidate) >= 2 else None


def _identifier_suffixes(work: dict[str, Any]) -> list[str]:
    suffixes: list[str] = []
    doi = _clean_doi(work.get("doi"))
    if doi:
        suffixes.append(doi)
        tail = doi.rsplit("/", 1)[-1].strip()
        if len(tail) >= 4:
            suffixes.append(tail)
    arxiv_id = _clean_arxiv_id(work.get("arxiv_id"))
    if arxiv_id and len(arxiv_id) >= 4:
        suffixes.append(arxiv_id)
    pmid = str(work.get("pmid") or "").strip().lower()
    if pmid and len(pmid) >= 5:
        suffixes.append(pmid)
    return list(dict.fromkeys(suffixes))


def _compute_title_scores(
    work_title: str,
    body_before_refs: str,
    pdf_meta_title: str | None,
) -> tuple[float, float, str | None]:
    work_tokens = set(_tokenize_title(work_title))
    head_slice = body_before_refs[:_BODY_CHECK_CHARS]
    head_tokens = set(_tokenize_title(head_slice))

    coverage = (
        round(len(work_tokens & head_tokens) / len(work_tokens), 4)
        if work_tokens
        else 0.0
    )

    lines = [
        line.strip().lstrip("#").strip()
        for line in body_before_refs[:_TITLE_WINDOW_CHARS].splitlines()
        if line.strip()
    ]
    candidates: list[str] = []
    if pdf_meta_title:
        candidates.append(pdf_meta_title)
    for idx, line in enumerate(lines[:25]):
        candidates.append(line)
        if idx + 1 < len(lines):
            candidates.append(f"{line} {lines[idx + 1]}")
        if idx + 2 < len(lines):
            candidates.append(f"{line} {lines[idx + 1]} {lines[idx + 2]}")

    best_jaccard = 0.0
    best_title: str | None = None
    if work_tokens:
        for cand in candidates:
            cand_tokens = set(_tokenize_title(cand))
            if not cand_tokens:
                continue
            union_size = len(work_tokens | cand_tokens)
            if union_size == 0:
                continue
            score = len(work_tokens & cand_tokens) / union_size
            if score > best_jaccard:
                best_jaccard = score
                best_title = cand[:200]

    if best_title is None:
        if pdf_meta_title:
            best_title = pdf_meta_title[:200]
        else:
            for line in lines[:10]:
                if len(line) >= 12 and not line.lower().startswith(("http", "doi:", "arxiv:")):
                    best_title = line[:200]
                    break

    return coverage, round(best_jaccard, 4), best_title


def verify_fulltext_metadata_match(
    work: dict[str, Any],
    *,
    text: str | None = None,
    pdf_bytes: bytes | None = None,
) -> dict[str, Any]:
    """Conservatively verify that fetched full text matches canonical work metadata."""
    checked_at = _utc_now_iso()
    pdf_meta_title: str | None = None
    raw_head = ""

    if isinstance(text, str) and text.strip():
        extracted_text = text
        raw_head = text[:_BODY_CHECK_CHARS]
        plain_for_count = _HTML_TAG_RE.sub(" ", extracted_text)
        readable_chars = len(re.sub(r"\s+", " ", plain_for_count).strip())
        stub_head = raw_head
    elif pdf_bytes:
        raw_bytes_head = pdf_bytes[:_BODY_CHECK_CHARS].decode("utf-8", errors="ignore")
        is_pdf_header = pdf_bytes.lstrip().startswith(b"%PDF-")
        if _HTML_DOC_RE.search(raw_bytes_head):
            extracted_text = ""
            readable_chars = len(re.sub(r"\s+", " ", _HTML_TAG_RE.sub(" ", raw_bytes_head)).strip())
            stub_head = raw_bytes_head
        else:
            extracted_text, pdf_meta_title = _extract_pdf_text_and_title(pdf_bytes)
            plain_for_count = _HTML_TAG_RE.sub(" ", extracted_text)
            readable_chars = len(re.sub(r"\s+", " ", plain_for_count).strip())
            stub_head = extracted_text[:_BODY_CHECK_CHARS] if is_pdf_header else (
                extracted_text[:_BODY_CHECK_CHARS] or raw_bytes_head
            )
    else:
        extracted_text = ""
        readable_chars = 0
        stub_head = ""

    # Rule 1: HTML or paywall landing stub.
    stub_reason = _detect_html_or_paywall_stub(stub_head, readable_chars)
    if stub_reason is not None:
        return {
            "status": "mismatch",
            "reason": stub_reason,
            "detected_doi": None,
            "detected_arxiv_id": None,
            "detected_title": None,
            "title_coverage": 0.0,
            "title_jaccard": 0.0,
            "readable_chars": readable_chars,
            "checked_at": checked_at,
        }

    # Rule 2: Too little readable text (e.g. image-only un-OCRed scan PDF).
    if readable_chars < _MIN_READABLE_CHARS:
        return {
            "status": "unverified",
            "reason": (
                f"Insufficient readable text ({readable_chars} chars < {_MIN_READABLE_CHARS}); "
                "cannot verify metadata."
            ),
            "detected_doi": None,
            "detected_arxiv_id": None,
            "detected_title": pdf_meta_title[:200] if pdf_meta_title else None,
            "title_coverage": 0.0,
            "title_jaccard": 0.0,
            "readable_chars": readable_chars,
            "checked_at": checked_at,
        }

    body_before_refs = _strip_after_references(extracted_text)
    header_text = body_before_refs[:_HEADER_CHARS]

    detected_doi = _extract_primary_doi(header_text)
    detected_arxiv_id = _extract_primary_arxiv_id(header_text)
    work_doi = _clean_doi(work.get("doi"))
    work_arxiv_id = _clean_arxiv_id(work.get("arxiv_id"))
    work_title = str(work.get("title") or "").strip()
    is_placeholder_title = not work_title or work_title.startswith("Seed paper (")

    title_coverage, title_jaccard, detected_title = _compute_title_scores(
        "" if is_placeholder_title else work_title,
        body_before_refs,
        pdf_meta_title,
    )

    doi_conflict = bool(work_doi and detected_doi and detected_doi != work_doi)
    arxiv_conflict = bool(
        work_arxiv_id and detected_arxiv_id and detected_arxiv_id != work_arxiv_id
    )

    # Rule 3: Conflicting primary DOI or arXiv ID with low title overlap.
    if (doi_conflict or arxiv_conflict) and (title_coverage < 0.45 and title_jaccard < 0.30):
        conflict_bits: list[str] = []
        if doi_conflict:
            conflict_bits.append(f"DOI {detected_doi} != {work_doi}")
        if arxiv_conflict:
            conflict_bits.append(f"arXiv {detected_arxiv_id} != {work_arxiv_id}")
        return {
            "status": "mismatch",
            "reason": (
                f"Conflicting identifier ({', '.join(conflict_bits)}) with low title overlap "
                f"(coverage={title_coverage:.2f}, jaccard={title_jaccard:.2f})."
            ),
            "detected_doi": detected_doi,
            "detected_arxiv_id": detected_arxiv_id,
            "detected_title": detected_title,
            "title_coverage": title_coverage,
            "title_jaccard": title_jaccard,
            "readable_chars": readable_chars,
            "checked_at": checked_at,
        }

    # Rule 4: Very low title overlap AND missing both first author last name and id suffix.
    if (
        not is_placeholder_title
        and _tokenize_title(work_title)
        and title_coverage < 0.30
        and title_jaccard < 0.18
    ):
        body_head_lower = _normalize_ascii(body_before_refs[:_BODY_CHECK_CHARS]).lower()
        first_author = _extract_first_author_last_name(work)
        has_author = bool(
            first_author
            and re.search(rf"\b{re.escape(first_author)}\b", body_head_lower)
        )
        suffixes = _identifier_suffixes(work)
        has_suffix = any(suffix in body_head_lower for suffix in suffixes)
        if not has_author and not has_suffix:
            return {
                "status": "mismatch",
                "reason": (
                    "Low title overlap and missing first-author/identifier match in opening "
                    f"text (coverage={title_coverage:.2f}, jaccard={title_jaccard:.2f})."
                ),
                "detected_doi": detected_doi,
                "detected_arxiv_id": detected_arxiv_id,
                "detected_title": detected_title,
                "title_coverage": title_coverage,
                "title_jaccard": title_jaccard,
                "readable_chars": readable_chars,
                "checked_at": checked_at,
            }

    # Rule 5: Otherwise matched.
    if work_doi and detected_doi == work_doi:
        reason = "DOI and opening content match canonical work metadata."
    elif work_arxiv_id and detected_arxiv_id == work_arxiv_id:
        reason = "arXiv ID and opening content match canonical work metadata."
    elif doi_conflict or arxiv_conflict:
        reason = "Identifier differs (e.g. preprint/published version) but title matches."
    else:
        reason = "Opening content is consistent with canonical work metadata."

    return {
        "status": "matched",
        "reason": reason,
        "detected_doi": detected_doi,
        "detected_arxiv_id": detected_arxiv_id,
        "detected_title": detected_title,
        "title_coverage": title_coverage,
        "title_jaccard": title_jaccard,
        "readable_chars": readable_chars,
        "checked_at": checked_at,
    }
