import re
import unicodedata
from typing import Any

from app.models import Author, NormalizedWork

_DOI_PREFIX_RE = re.compile(r"^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)", re.IGNORECASE)
_ARXIV_URL_RE = re.compile(
    r"^(?:https?://arxiv\.org/(?:abs|pdf)/|arxiv:\s*)",
    re.IGNORECASE,
)
_ARXIV_VERSION_RE = re.compile(r"v\d+$", re.IGNORECASE)
_OPENALEX_PREFIX_RE = re.compile(r"^https?://openalex\.org/", re.IGNORECASE)
_NON_ALNUM_RE = re.compile(r"[^a-z0-9\s]")
_WHITESPACE_RE = re.compile(r"\s+")
_DIGITS_RE = re.compile(r"\d+")


def normalize_doi(doi: str | None) -> str | None:
    """Normalize a DOI string to bare lowercase form."""
    if not doi:
        return None
    cleaned = _DOI_PREFIX_RE.sub("", doi.strip()).strip().rstrip(".,;")
    cleaned = cleaned.lower()
    return cleaned if "/" in cleaned else None


def normalize_arxiv_id(arxiv_id: str | None) -> str | None:
    """Normalize an arXiv identifier, stripping URLs, .pdf suffix, and version tags."""
    if not arxiv_id:
        return None
    cleaned = _ARXIV_URL_RE.sub("", arxiv_id.strip()).strip()
    if cleaned.lower().endswith(".pdf"):
        cleaned = cleaned[:-4]
    cleaned = _ARXIV_VERSION_RE.sub("", cleaned).strip().lower()
    return cleaned or None


def normalize_pmid(pmid: str | None) -> str | None:
    """Normalize a PubMed ID to digits only."""
    if not pmid:
        return None
    raw = str(pmid).strip()
    match = _DIGITS_RE.search(raw)
    return match.group(0) if match else None


def normalize_openalex_id(openalex_id: str | None) -> str | None:
    """Normalize an OpenAlex work ID to uppercase W-number form (e.g. 'W12345')."""
    if not openalex_id:
        return None
    cleaned = _OPENALEX_PREFIX_RE.sub("", openalex_id.strip()).strip()
    cleaned = cleaned.upper()
    return cleaned if cleaned.startswith("W") and cleaned[1:].isdigit() else None


def normalize_s2_id(s2_id: str | None) -> str | None:
    """Normalize a Semantic Scholar paper ID."""
    if not s2_id:
        return None
    cleaned = s2_id.strip().lower()
    return cleaned or None


def compute_title_fingerprint(title: str | None) -> str:
    """Compute a deterministic lowercase alphanumeric fingerprint for a paper title."""
    if not title:
        return ""
    normalized = unicodedata.normalize("NFKD", title)
    ascii_text = normalized.encode("ascii", "ignore").decode("ascii").lower()
    stripped = _NON_ALNUM_RE.sub(" ", ascii_text)
    return _WHITESPACE_RE.sub(" ", stripped).strip()


def canonicalize_work(work: NormalizedWork) -> NormalizedWork:
    """Return a copy of work with all identifiers and title fingerprint normalized."""
    title = _WHITESPACE_RE.sub(" ", work.title).strip()
    return work.model_copy(
        update={
            "title": title,
            "doi": normalize_doi(work.doi),
            "arxiv_id": normalize_arxiv_id(work.arxiv_id),
            "pmid": normalize_pmid(work.pmid),
            "openalex_id": normalize_openalex_id(work.openalex_id),
            "s2_paper_id": normalize_s2_id(work.s2_paper_id),
            "title_fingerprint": work.title_fingerprint or compute_title_fingerprint(title),
        }
    )


def work_identity_keys(work: NormalizedWork) -> list[tuple[str, str]]:
    """Return ordered canonical dedup keys (DOI, arXiv, PMID, OpenAlex, S2, fingerprint)."""
    keys: list[tuple[str, str]] = []
    if work.doi:
        keys.append(("doi", work.doi))
    if work.arxiv_id:
        keys.append(("arxiv_id", work.arxiv_id))
    if work.pmid:
        keys.append(("pmid", work.pmid))
    if work.openalex_id:
        keys.append(("openalex_id", work.openalex_id))
    if work.s2_paper_id:
        keys.append(("s2_paper_id", work.s2_paper_id))
    if work.title_fingerprint:
        keys.append(("title_fingerprint", work.title_fingerprint))
    return keys


def _merge_authors(primary: list[Author], secondary: list[Author]) -> list[Author]:
    if not primary:
        return list(secondary)
    if not secondary:
        return list(primary)
    if len(secondary) > len(primary):
        return list(secondary)
    merged: list[Author] = []
    for idx, author in enumerate(primary):
        other = secondary[idx] if idx < len(secondary) else None
        if other and author.name.lower() == other.name.lower():
            merged.append(
                Author(
                    name=author.name,
                    affiliation=author.affiliation or other.affiliation,
                    orcid=author.orcid or other.orcid,
                )
            )
        else:
            merged.append(author)
    return merged


def _merge_metadata(base: dict[str, Any], extra: dict[str, Any]) -> dict[str, Any]:
    merged = dict(base)
    for key, value in extra.items():
        if value is None:
            continue
        existing = merged.get(key)
        if existing is None or existing == "" or existing == []:
            merged[key] = value
        elif (
            isinstance(existing, int | float)
            and isinstance(value, int | float)
            and key in {"citation_count", "cited_by_count", "influential_citation_count"}
        ):
            merged[key] = max(existing, value)
    return merged


def merge_works(base: NormalizedWork, incoming: NormalizedWork) -> NormalizedWork:
    """Merge metadata from incoming work into base without discarding richer data."""
    abstract = base.abstract
    if incoming.abstract and (not abstract or len(incoming.abstract) > len(abstract)):
        abstract = incoming.abstract

    published_at = base.published_at or incoming.published_at
    if base.published_at and incoming.published_at:
        published_at = min(base.published_at, incoming.published_at)

    return base.model_copy(
        update={
            "title": base.title if len(base.title) >= len(incoming.title) else incoming.title,
            "abstract": abstract,
            "authors": _merge_authors(base.authors, incoming.authors),
            "venue": base.venue or incoming.venue,
            "published_at": published_at,
            "doi": base.doi or incoming.doi,
            "arxiv_id": base.arxiv_id or incoming.arxiv_id,
            "pmid": base.pmid or incoming.pmid,
            "openalex_id": base.openalex_id or incoming.openalex_id,
            "s2_paper_id": base.s2_paper_id or incoming.s2_paper_id,
            "oa_url": base.oa_url or incoming.oa_url,
            "title_fingerprint": base.title_fingerprint or incoming.title_fingerprint,
            "metadata": _merge_metadata(base.metadata, incoming.metadata),
            "discovery_channel": base.discovery_channel or incoming.discovery_channel,
        }
    )


def deduplicate_works(works: list[NormalizedWork]) -> list[tuple[NormalizedWork, list[str]]]:
    """Deduplicate works across channels using union-find over canonical IDs.

    Priority order: DOI -> arXiv ID -> PMID -> OpenAlex ID -> S2 ID -> title fingerprint.
    Returns list of (merged_work, sorted_unique_channels).
    """
    if not works:
        return []

    canonical = [canonicalize_work(w) for w in works]
    n = len(canonical)
    parent = list(range(n))

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb

    seen_by_key: dict[tuple[str, str], int] = {}
    for idx, work in enumerate(canonical):
        for key in work_identity_keys(work):
            if key in seen_by_key:
                union(seen_by_key[key], idx)
            else:
                seen_by_key[key] = idx

    clusters: dict[int, list[NormalizedWork]] = {}
    for idx, work in enumerate(canonical):
        root = find(idx)
        clusters.setdefault(root, []).append(work)

    results: list[tuple[NormalizedWork, list[str]]] = []
    for root in sorted(clusters):
        items = clusters[root]
        merged = items[0]
        channels: set[str] = set()
        if merged.discovery_channel:
            channels.add(merged.discovery_channel)
        for item in items[1:]:
            merged = merge_works(merged, item)
            if item.discovery_channel:
                channels.add(item.discovery_channel)
        results.append((merged, sorted(channels)))
    return results
