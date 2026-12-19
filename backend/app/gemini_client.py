import json
import math
from typing import Any, TypeVar

from google import genai
from google.genai import types
from pydantic import BaseModel
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from app.config import Settings
from app.models import (
    AreaQueryPlan,
    DeepAnalysisOutput,
    FullTextResult,
    NormalizedWork,
    TriageCardOutput,
)

T = TypeVar("T", bound=BaseModel)

_MAX_TEXT_CHARS = 250_000
_EMBED_BATCH_SIZE = 100


def _l2_normalize(vec: list[float]) -> list[float]:
    norm = math.sqrt(sum(v * v for v in vec))
    if norm == 0.0:
        return [0.0 for _ in vec]
    return [v / norm for v in vec]


def _clamp_score(value: float) -> float:
    return max(0.0, min(1.0, float(value)))


class GeminiClient:
    """Wrapper around the google-genai SDK for embeddings and structured outputs."""

    def __init__(self, settings: Settings, client: Any | None = None) -> None:
        self.settings = settings
        self._client = (
            client if client is not None else genai.Client(api_key=settings.gemini_api_key)
        )

    @retry(
        reraise=True,
        stop=stop_after_attempt(3),
        wait=wait_exponential(multiplier=1, min=1, max=8),
        retry=retry_if_exception_type((ConnectionError, TimeoutError)),
    )
    def embed_text(self, text: str) -> list[float]:
        """Embed a single text string and return an L2-normalized vector."""
        clean = text.strip() or " "
        response = self._client.models.embed_content(
            model=self.settings.gemini_embedding_model,
            contents=clean,
            config=types.EmbedContentConfig(
                output_dimensionality=self.settings.embedding_dimensions
            ),
        )
        values = list(response.embeddings[0].values)
        return _l2_normalize([float(v) for v in values])

    @retry(
        reraise=True,
        stop=stop_after_attempt(3),
        wait=wait_exponential(multiplier=1, min=1, max=8),
        retry=retry_if_exception_type((ConnectionError, TimeoutError)),
    )
    def embed_texts(self, texts: list[str]) -> list[list[float]]:
        """Embed multiple texts in batches and return L2-normalized vectors."""
        if not texts:
            return []
        results: list[list[float]] = []
        for start in range(0, len(texts), _EMBED_BATCH_SIZE):
            batch = [t.strip() or " " for t in texts[start : start + _EMBED_BATCH_SIZE]]
            response = self._client.models.embed_content(
                model=self.settings.gemini_embedding_model,
                contents=batch,
                config=types.EmbedContentConfig(
                    output_dimensionality=self.settings.embedding_dimensions
                ),
            )
            for emb in response.embeddings:
                results.append(_l2_normalize([float(v) for v in emb.values]))
        return results

    def _generate_structured(
        self,
        *,
        model: str,
        contents: list[Any] | str,
        schema: type[T],
        system_instruction: str,
        temperature: float = 0.2,
    ) -> T:
        config = types.GenerateContentConfig(
            response_mime_type="application/json",
            response_schema=schema,
            system_instruction=system_instruction,
            temperature=temperature,
        )
        response = self._client.models.generate_content(
            model=model,
            contents=contents,
            config=config,
        )
        parsed = getattr(response, "parsed", None)
        if isinstance(parsed, schema):
            return parsed
        if isinstance(parsed, dict):
            return schema.model_validate(parsed)
        raw_text = getattr(response, "text", None) or ""
        return schema.model_validate_json(raw_text)

    def expand_area_query(
        self,
        area_name: str,
        description: str,
        existing_config: dict[str, Any],
    ) -> AreaQueryPlan:
        """Expand a natural-language scientific area into search queries and filters."""
        system = (
            "You are a scientific literature retrieval planner. Produce focused, high-recall "
            "academic search queries, keywords, arXiv category codes (e.g. cs.LG, q-bio.BM), "
            "bioRxiv categories (lowercase, e.g. bioinformatics, neuroscience) when relevant, "
            "and optional exclude_terms to cut noise."
        )
        prompt = (
            f"Scientific area name: {area_name}\n"
            f"Description: {description}\n"
            f"Existing query_config: {json.dumps(existing_config, ensure_ascii=False)}\n\n"
            "Return 3-5 concise search queries suitable for OpenAlex/Europe PMC/arXiv, "
            "6-12 keywords, relevant arXiv and bioRxiv categories (empty list if not applicable), "
            "and any obvious exclude_terms."
        )
        return self._generate_structured(
            model=self.settings.gemini_triage_model,
            contents=prompt,
            schema=AreaQueryPlan,
            system_instruction=system,
            temperature=0.2,
        )

    def generate_triage_card(
        self,
        area_name: str,
        area_description: str,
        work: NormalizedWork,
        channels: list[str],
        similar_included_titles: list[str],
    ) -> TriageCardOutput:
        """Generate a fast mobile triage card (relevance score, TL;DR, rationale)."""
        system = (
            "You are a research assistant triaging newly published papers for a single "
            "scientific area. Be accurate, grounded strictly in the provided title/abstract, "
            "and concise for fast mobile reading."
        )
        authors_str = ", ".join(a.name for a in work.authors[:6])
        if len(work.authors) > 6:
            authors_str += f" (+{len(work.authors) - 6} more)"
        similar_block = (
            "\n".join(f"- {t}" for t in similar_included_titles[:5])
            if similar_included_titles
            else "None yet."
        )
        prompt = (
            f"Area: {area_name}\n"
            f"Area description: {area_description}\n"
            f"Discovery channels: {', '.join(channels) or 'unknown'}\n"
            f"Most similar included papers in this area:\n{similar_block}\n\n"
            f"Candidate paper:\n"
            f"Title: {work.title}\n"
            f"Authors: {authors_str or 'Unknown'}\n"
            f"Venue: {work.venue or 'Unknown'}\n"
            f"Published: {work.published_at.isoformat() if work.published_at else 'Unknown'}\n"
            f"Abstract: {work.abstract or 'No abstract available.'}\n\n"
            "Score relevance from 0.0 to 1.0, write a 1-2 sentence TL;DR, and explain concisely "
            "why this paper matches (or misses) this specific area."
        )
        output = self._generate_structured(
            model=self.settings.gemini_triage_model,
            contents=prompt,
            schema=TriageCardOutput,
            system_instruction=system,
            temperature=0.1,
        )
        return output.model_copy(update={"relevance_score": _clamp_score(output.relevance_score)})

    def analyze_paper(
        self,
        area_name: str,
        area_description: str,
        work: dict[str, Any],
        fulltext: FullTextResult,
        prior_papers: list[dict[str, Any]],
        active_questions: list[dict[str, Any]],
    ) -> DeepAnalysisOutput:
        """Run deep structured synthesis on a paper relative to one scientific area."""
        system = (
            "You are an expert scientific analyst maintaining a per-area knowledge frontier. "
            "Extract grounded claims, methods, datasets, limitations, and verbatim grounding "
            "quotes. Relate the paper ONLY to the provided prior paper work_ids, and emit "
            "atomic question mutations referencing existing question ids when updating them. "
            "Do not fabricate IDs, statistics, or citations."
        )
        prior_summary = [
            {
                "work_id": p.get("work_id") or p.get("id"),
                "title": p.get("title"),
                "published_at": str(p.get("published_at") or ""),
                "venue": p.get("venue"),
                "similarity": p.get("similarity"),
                "summary": p.get("main_findings_summary") or p.get("abstract") or "",
            }
            for p in prior_papers
        ]
        questions_summary = [
            {
                "id": q.get("id"),
                "question_text": q.get("question_text"),
                "status": q.get("status"),
                "rationale": q.get("rationale"),
            }
            for q in active_questions
        ]
        header = (
            f"Scientific area: {area_name}\n"
            f"Area description: {area_description}\n\n"
            f"Paper metadata:\n"
            f"- Title: {work.get('title')}\n"
            f"- Venue: {work.get('venue') or 'Unknown'}\n"
            f"- Published: {work.get('published_at') or 'Unknown'}\n"
            f"- DOI: {work.get('doi') or 'n/a'}\n"
            f"- Full-text source: {fulltext.source}\n\n"
            f"Prior included papers in this area (use exact work_id values for relations):\n"
            f"{json.dumps(prior_summary, ensure_ascii=False)}\n\n"
            f"Active scientific questions in this area (use exact id values when mutating):\n"
            f"{json.dumps(questions_summary, ensure_ascii=False)}\n\n"
        )

        use_pdf_bytes = bool(
            fulltext.pdf_bytes and (fulltext.text is None or len(fulltext.text.strip()) < 500)
        )
        if use_pdf_bytes and fulltext.pdf_bytes is not None:
            contents: list[Any] = [
                types.Part.from_bytes(data=fulltext.pdf_bytes, mime_type="application/pdf"),
                header + "Analyze the attached PDF and return the structured deep analysis JSON.",
            ]
        else:
            body_text = (fulltext.text or "").strip()
            if body_text:
                if len(body_text) > _MAX_TEXT_CHARS:
                    body_text = body_text[:_MAX_TEXT_CHARS] + "\n\n[Truncated]"
                source_block = f"Paper full text:\n{body_text}"
            else:
                source_block = (
                    "Full text unavailable; analyze from abstract only:\n"
                    f"{work.get('abstract') or 'No abstract available.'}"
                )
            contents = [
                header
                + source_block
                + "\n\nReturn the structured deep analysis JSON grounded strictly in the text."
            ]

        output = self._generate_structured(
            model=self.settings.gemini_analysis_model,
            contents=contents,
            schema=DeepAnalysisOutput,
            system_instruction=system,
            temperature=0.1,
        )
        clamped_relations = [
            rel.model_copy(update={"similarity_score": _clamp_score(rel.similarity_score)})
            for rel in output.relations
        ]
        return output.model_copy(
            update={
                "novelty_score": _clamp_score(output.novelty_score),
                "relations": clamped_relations,
            }
        )
