import math
from datetime import date
from typing import Any, Literal

from pydantic import BaseModel, Field, field_validator


def snap_half_step(value: Any) -> float | None:
    """Clamp a Pareto score to [1.0, 5.0] and snap half-up to 0.5 increments."""
    if value is None:
        return None
    if isinstance(value, bool):
        raise ValueError("Boolean is not a valid Pareto score.")  # noqa: TRY004
    if isinstance(value, str) and not value.strip():
        return None
    num = float(value)
    if not math.isfinite(num):
        raise ValueError("Pareto score must be finite.")
    clamped = max(1.0, min(5.0, num))
    return math.floor(clamped * 2.0 + 0.5) / 2.0


class Author(BaseModel):
    name: str
    affiliation: str | None = None
    orcid: str | None = None


class NormalizedWork(BaseModel):
    title: str
    abstract: str | None = None
    authors: list[Author] = Field(default_factory=list)
    venue: str | None = None
    published_at: date | None = None
    doi: str | None = None
    arxiv_id: str | None = None
    pmid: str | None = None
    openalex_id: str | None = None
    s2_paper_id: str | None = None
    oa_url: str | None = None
    title_fingerprint: str = ""
    metadata: dict[str, Any] = Field(default_factory=dict)
    discovery_channel: str = ""


class AreaQueryPlan(BaseModel):
    search_queries: list[str]
    keywords: list[str]
    arxiv_categories: list[str] = Field(default_factory=list)
    biorxiv_categories: list[str] = Field(default_factory=list)
    exclude_terms: list[str] = Field(default_factory=list)


class AreaRefinementOutput(BaseModel):
    description: str
    search_queries: list[str]
    keywords: list[str]
    arxiv_categories: list[str] = Field(default_factory=list)
    biorxiv_categories: list[str] = Field(default_factory=list)
    exclude_terms: list[str] = Field(default_factory=list)
    rationale: str = ""


class TriageCardOutput(BaseModel):
    relevance_score: float = Field(description="Relevance score between 0.0 and 1.0")
    tldr: str = Field(description="Concise 1-2 sentence TL;DR for mobile triage card")
    match_rationale: str = Field(description="Why this paper matches or misses the area")


class FindingsStructured(BaseModel):
    core_claim: str
    methodology: str
    key_results: list[str]
    limitations: list[str]
    evidence_strength: Literal["strong", "moderate", "preliminary"]
    grounding_quotes: list[str] = Field(default_factory=list)


class PaperRelationOutput(BaseModel):
    target_work_id: str
    relation_type: Literal[
        "extends",
        "contradicts",
        "replicates",
        "borrows_method",
        "opens_new_branch",
        "supersedes",
        "related",
    ]
    similarity_score: float = Field(description="Similarity score between 0.0 and 1.0")
    explanation: str


QuestionArchetype = Literal[
    "foundational_gap",
    "contradiction_resolution",
    "method_transfer",
    "scaling_hypothesis",
    "assay_benchmark",
    "pareto_bridge",
]
QuestionTierProfile = Literal["t1_core", "t1_t2_bridge", "t2_outward"]
EvidenceRole = Literal[
    "motivates",
    "supports",
    "complicates",
    "contradicts",
    "method_enabler",
    "partially_addresses",
    "resolves",
]
EvidencePolarity = Literal["supporting", "complicating", "contradicting", "neutral"]


class EvidenceLinkOutput(BaseModel):
    work_id: str
    evidence_role: EvidenceRole = "supports"
    polarity: EvidencePolarity = "supporting"
    confidence: float = Field(default=0.8, ge=0.0, le=1.0)
    finding_note: str


class BridgeRecipeOutput(BaseModel):
    t1_chassis: str
    t2_intrusion: str
    dropped_leap: str


class ChildQuestionSpec(BaseModel):
    short_title: str | None = None
    question_text: str
    rationale: str | None = None
    archetype: QuestionArchetype | None = None
    tier_profile: QuestionTierProfile | None = None
    impact_score: float | None = Field(default=None, ge=1.0, le=5.0)
    impact_rationale: str | None = None
    feasibility_score: float | None = Field(default=None, ge=1.0, le=5.0)
    feasibility_rationale: str | None = None
    unlock_summary: str | None = None
    first_wedge: str | None = None
    evidence_links: list[EvidenceLinkOutput] = Field(default_factory=list)

    @field_validator("impact_score", "feasibility_score", mode="before")
    @classmethod
    def _snap_pareto_scores(cls, value: Any) -> float | None:
        return snap_half_step(value)


class QuestionMutation(BaseModel):
    action: Literal[
        "create",
        "refine",
        "add_evidence",
        "partially_address",
        "resolve",
        "branch",
        "split",
        "merge",
        "bridge",
        "archive",
    ]
    question_id: str | None = None
    short_title: str | None = None
    question_text: str = ""
    rationale: str | None = None
    summary: str = ""
    supporting_work_id: str | None = None
    parent_question_ids: list[str] = Field(default_factory=list)
    source_question_ids: list[str] = Field(default_factory=list)
    survivor_question_id: str | None = None
    archetype: QuestionArchetype | None = None
    tier_profile: QuestionTierProfile | None = None
    impact_score: float | None = Field(default=None, ge=1.0, le=5.0)
    impact_rationale: str | None = None
    feasibility_score: float | None = Field(default=None, ge=1.0, le=5.0)
    feasibility_rationale: str | None = None
    unlock_summary: str | None = None
    first_wedge: str | None = None
    bridge_recipe: BridgeRecipeOutput | None = None
    evidence_links: list[EvidenceLinkOutput] = Field(default_factory=list)
    children: list[ChildQuestionSpec] = Field(default_factory=list)

    @field_validator("impact_score", "feasibility_score", mode="before")
    @classmethod
    def _snap_pareto_scores(cls, value: Any) -> float | None:
        return snap_half_step(value)


class PaperQuestionAnswerOutput(BaseModel):
    question_id: str
    answer_text: str
    confidence: Literal["high", "medium", "not_stated"] = "medium"
    evidence_quote: str | None = None


class BackfillAnswersOutput(BaseModel):
    question_answers: list[PaperQuestionAnswerOutput] = Field(default_factory=list)


class AreaSynthesisAnswerOutput(BaseModel):
    question_id: str
    answer_markdown: str
    cited_work_ids: list[str] = Field(default_factory=list)


class AreaSynthesisBatchOutput(BaseModel):
    answers: list[AreaSynthesisAnswerOutput] = Field(default_factory=list)


class FrontierSynthesisOutput(BaseModel):
    question_mutations: list[QuestionMutation] = Field(default_factory=list)


class DeepAnalysisOutput(BaseModel):
    main_findings_summary: str
    findings_structured: FindingsStructured
    frontier_movement_summary: str
    methods_tags: list[str] = Field(default_factory=list)
    datasets_tags: list[str] = Field(default_factory=list)
    novelty_score: float = Field(description="Novelty score between 0.0 and 1.0")
    relations: list[PaperRelationOutput] = Field(default_factory=list)
    question_mutations: list[QuestionMutation] = Field(default_factory=list)
    question_answers: list[PaperQuestionAnswerOutput] = Field(default_factory=list)


class FullTextResult(BaseModel):
    source: Literal[
        "none",
        "epmc_xml",
        "arxiv_src",
        "oa_pdf",
        "manual_upload",
        "bibsam_institutional",
    ]
    text: str | None = None
    pdf_bytes: bytes | None = None
    storage_path: str | None = None
    mime_type: str | None = None
