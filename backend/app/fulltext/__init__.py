"""Full-text acquisition cascade and providers for skim.sci."""

from app.fulltext.base import FullTextProvider
from app.fulltext.cascade import FullTextCascade, build_default_cascade
from app.fulltext.providers import (
    ArxivSourceProvider,
    BibsamInstitutionalProvider,
    EuropePmcXmlProvider,
    OpenAccessPdfProvider,
    StorageUploadProvider,
    parse_jats_xml_to_markdown,
)

__all__ = [
    "ArxivSourceProvider",
    "BibsamInstitutionalProvider",
    "EuropePmcXmlProvider",
    "FullTextCascade",
    "FullTextProvider",
    "OpenAccessPdfProvider",
    "StorageUploadProvider",
    "build_default_cascade",
    "parse_jats_xml_to_markdown",
]
