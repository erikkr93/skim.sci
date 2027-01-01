import json
import logging
import math
from typing import Any, TypeVar

from google import genai
from google.genai import types
from pydantic import BaseModel, ValidationError
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from app.config import Settings
from app.models import (
    AreaQueryPlan,
    AreaRefinementOutput,
    AreaSynthesisAnswerOutput,
    AreaSynthesisBatchOutput,
    BackfillAnswersOutput,
    DeepAnalysisOutput,
    FrontierSynthesisOutput,
    FullTextResult,
    NormalizedWork,
    QuestionMutation,
    TriageCardOutput,
)
from app.prompts import resolve_prompt

T = TypeVar("T", bound=BaseModel)

logger = logging.getLogger(__name__)

_MAX_TEXT_CHARS = 250_000
_EMBED_BATCH_SIZE = 100
_VALID_THINKING_LEVELS = frozenset({"minimal", "low", "medium", "high", "xhigh"})
_SYNTHESIS_MAX_OUTPUT_TOKENS = 65_536
_CONCISE_RETRY_SUFFIX = (
    "\n\nCRITICAL OUTPUT CONSTRAINT: Keep every rationale, summary, and finding_note concise "
    "(1-2 sentences, <=40 words each) and cap mutations to <=12 so the complete JSON terminates "
    "cleanly."
)


def _l2_normalize(vec: list[float]) -> list[float]:
    norm = math.sqrt(sum(v * v for v in vec))
    if norm == 0.0:
        return [0.0 for _ in vec]
    return [v / norm for v in vec]


def _clamp_score(value: float) -> float:
    return max(0.0, min(1.0, float(value)))


def _format_synthesis_paper(item: dict[str, Any], tier_label: str) -> dict[str, Any]:
    work = item.get("work") if isinstance(item.get("work"), dict) else {}
    analysis = item.get("analysis") if isinstance(item.get("analysis"), dict) else {}
    answers = item.get("answers") or []
    formatted_answers = [
        {
            "label": a.get("label") or a.get("question_id"),
            "answer": a.get("answer_text"),
            "confidence": a.get("confidence"),
        }
        for a in answers
        if a.get("answer_text")
    ]
    raw_structured = analysis.get("findings_structured")
    findings_structured: dict[str, Any] | None = None
    if isinstance(raw_structured, dict):
        findings_structured = {
            key: raw_structured.get(key)
            for key in (
                "core_claim",
                "methodology",
                "key_results",
                "limitations",
                "evidence_strength",
            )
            if raw_structured.get(key) not in (None, "", [])
        } or None

    methods_tags = [str(t) for t in (analysis.get("methods_tags") or []) if t]
    datasets_tags = [str(t) for t in (analysis.get("datasets_tags") or []) if t]
    is_t2 = "TIER 2" in tier_label.upper()

    payload: dict[str, Any] = {
        "tier": tier_label,
        "tier_role": (
            "bridging_methods_datasets_counterexamples"
            if is_t2
            else "canonical_foundation_and_baselines"
        ),
        "work_id": item.get("work_id") or work.get("id"),
        "title": work.get("title"),
        "published_at": str(work.get("published_at") or ""),
        "decided_at": str(item.get("decided_at") or ""),
        "venue": work.get("venue"),
        "novelty_score": analysis.get("novelty_score"),
        "summary": (
            analysis.get("main_findings_summary")
            or item.get("tldr")
            or work.get("abstract")
            or ""
        ),
        "frontier_movement": analysis.get("frontier_movement_summary") or "",
        "findings_structured": findings_structured,
        "methods_tags": methods_tags,
        "datasets_tags": datasets_tags,
        "extraction_answers": formatted_answers,
    }
    if is_t2:
        if methods_tags:
            payload["transferable_methods"] = (
                f"[Transferable Methods: {', '.join(methods_tags)}]"
            )
        if datasets_tags:
            payload["transferable_datasets_assays"] = (
                f"[Transferable Datasets/Assays: {', '.join(datasets_tags)}]"
            )
    else:
        payload["foundation_note"] = (
            "Canonical T1 foundation: defining invariants, core problem regimes, primary baselines."
        )
    return payload


def _normalize_thinking_level(thinking_level: str | None) -> str | None:
    if not isinstance(thinking_level, str):
        return None
    cleaned = thinking_level.strip().lower()
    if not cleaned:
        return None
    if cleaned not in _VALID_THINKING_LEVELS:
        raise ValueError(
            f"Invalid thinking_level {thinking_level!r}; "
            f"expected one of {sorted(_VALID_THINKING_LEVELS)}"
        )
    return cleaned


def _step_down_thinking_level(level: str | None) -> str | None:
    return {
        "xhigh": "high",
        "high": "medium",
        "medium": "low",
    }.get(level or "")


def _salvage_truncated_list_output(raw_text: str, schema: type[T]) -> T | None:
    """Recover complete leading list items from a MAX_TOKENS-truncated JSON payload."""
    if not raw_text:
        return None
    if schema is FrontierSynthesisOutput:
        list_key = "question_mutations"
        item_model: type[BaseModel] = QuestionMutation
    elif schema is AreaSynthesisBatchOutput:
        list_key = "answers"
        item_model = AreaSynthesisAnswerOutput
    else:
        return None

    key_idx = raw_text.find(f'"{list_key}"')
    if key_idx < 0:
        return None
    colon_idx = raw_text.find(":", key_idx + len(list_key) + 2)
    if colon_idx < 0:
        return None
    bracket_idx = raw_text.find("[", colon_idx + 1)
    if bracket_idx < 0:
        return None

    decoder = json.JSONDecoder()
    pos = bracket_idx + 1
    length = len(raw_text)
    recovered: list[Any] = []

    while pos < length:
        while pos < length and raw_text[pos] in " \t\r\n,":
            pos += 1
        if pos >= length or raw_text[pos] == "]":
            break
        try:
            obj, end_pos = decoder.raw_decode(raw_text, pos)
        except json.JSONDecodeError:
            break
        pos = end_pos
        if isinstance(obj, dict):
            try:
                recovered.append(item_model.model_validate(obj))
            except ValidationError:
                continue

    if not recovered:
        return None
    try:
        return schema.model_validate({list_key: recovered})
    except ValidationError:
        return None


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

    def _call_with_config_fallback(
        self,
        *,
        model: str,
        contents: list[Any] | str,
        config_kwargs: dict[str, Any],
    ) -> Any:
        working_kwargs = dict(config_kwargs)
        for _ in range(3):
            config = types.GenerateContentConfig(**working_kwargs)
            try:
                return self._client.models.generate_content(
                    model=model,
                    contents=contents,
                    config=config,
                )
            except Exception as exc:
                err_msg = str(exc).lower()
                if "thinking_config" in working_kwargs and (
                    "thinking_config" in err_msg
                    or "thinking_level" in err_msg
                    or "thinkingconfig" in err_msg
                    or "thinkinglevel" in err_msg
                    or "thinking" in err_msg
                ):
                    logger.warning(
                        "Model %s rejected thinking_config (%s); retrying without thinking_config.",
                        model,
                        exc,
                    )
                    working_kwargs.pop("thinking_config", None)
                    continue
                if "max_output_tokens" in working_kwargs and (
                    "max_output_tokens" in err_msg
                    or "maxoutputtokens" in err_msg
                    or "output_tokens" in err_msg
                    or "output token" in err_msg
                ):
                    logger.warning(
                        "Model %s rejected max_output_tokens (%s); retrying without cap.",
                        model,
                        exc,
                    )
                    working_kwargs.pop("max_output_tokens", None)
                    continue
                raise
        return self._client.models.generate_content(
            model=model,
            contents=contents,
            config=types.GenerateContentConfig(**working_kwargs),
        )

    def _log_response_telemetry(
        self,
        *,
        model: str,
        response: Any,
    ) -> tuple[str, bool]:
        raw_candidates = getattr(response, "candidates", None)
        candidates_present = isinstance(raw_candidates, list) and len(raw_candidates) > 0
        finish_reason = (
            str(getattr(raw_candidates[0], "finish_reason", "") or "")
            if candidates_present
            else ""
        )
        usage = getattr(response, "usage_metadata", None)
        thoughts_tokens = getattr(usage, "thoughts_token_count", None)
        output_tokens = getattr(usage, "candidates_token_count", None)
        logger.info(
            "Gemini structured call model=%s finish_reason=%s thoughts_tokens=%s output_tokens=%s",
            model,
            finish_reason or "n/a",
            thoughts_tokens,
            output_tokens,
        )
        return finish_reason, candidates_present

    def _parse_structured_response(self, response: Any, schema: type[T]) -> tuple[T, str]:
        raw_text = getattr(response, "text", None) or ""
        parsed = getattr(response, "parsed", None)
        if isinstance(parsed, schema):
            return parsed, raw_text
        if isinstance(parsed, dict):
            return schema.model_validate(parsed), raw_text
        return schema.model_validate_json(raw_text), raw_text

    def _is_starved_empty_output(
        self,
        parsed: BaseModel,
        finish_reason: str,
        candidates_present: bool,
    ) -> bool:
        if not candidates_present or "MAX_TOKENS" not in finish_reason.upper():
            return False
        if isinstance(parsed, AreaSynthesisBatchOutput):
            return not parsed.answers
        if isinstance(parsed, FrontierSynthesisOutput):
            return not parsed.question_mutations
        return False

    def _generate_structured(
        self,
        *,
        model: str,
        contents: list[Any] | str,
        schema: type[T],
        system_instruction: str,
        temperature: float = 0.2,
        thinking_level: str | None = None,
        max_output_tokens: int | None = None,
    ) -> T:
        config_kwargs: dict[str, Any] = {
            "response_mime_type": "application/json",
            "response_schema": schema,
            "system_instruction": system_instruction,
        }
        # Gemini 4-era models ignore legacy sampling temperature; omit it cleanly.
        if not model.lower().startswith(("gemini-4", "gemini-helium")):
            config_kwargs["temperature"] = temperature
        normalized_level = _normalize_thinking_level(thinking_level)
        if normalized_level is not None:
            config_kwargs["thinking_config"] = types.ThinkingConfig(
                thinking_level=normalized_level
            )
        if max_output_tokens is not None:
            config_kwargs["max_output_tokens"] = int(max_output_tokens)

        response = self._call_with_config_fallback(
            model=model,
            contents=contents,
            config_kwargs=config_kwargs,
        )
        finish_reason = ""
        candidates_present = False
        if normalized_level is not None or max_output_tokens is not None:
            finish_reason, candidates_present = self._log_response_telemetry(
                model=model,
                response=response,
            )

        raw_text = ""
        initial_error: ValidationError | None = None
        should_retry = False
        try:
            result, raw_text = self._parse_structured_response(response, schema)
            if self._is_starved_empty_output(result, finish_reason, candidates_present):
                logger.warning(
                    "Model %s hit MAX_TOKENS with empty %s output; retrying with stepped-down "
                    "thinking.",
                    model,
                    schema.__name__,
                )
                should_retry = True
            else:
                return result
        except ValidationError as exc:
            raw_text = getattr(response, "text", None) or ""
            initial_error = exc
            should_retry = schema in (FrontierSynthesisOutput, AreaSynthesisBatchOutput)
            if not should_retry:
                raise
            logger.warning(
                "Model %s returned invalid/truncated JSON for %s (%s); retrying once.",
                model,
                schema.__name__,
                exc,
            )

        retry_kwargs = dict(config_kwargs)
        next_level = _step_down_thinking_level(normalized_level)
        if next_level is not None:
            retry_kwargs["thinking_config"] = types.ThinkingConfig(thinking_level=next_level)
        else:
            retry_kwargs.pop("thinking_config", None)
        retry_contents: list[Any] | str = (
            contents + _CONCISE_RETRY_SUFFIX if isinstance(contents, str) else contents
        )

        retry_response = self._call_with_config_fallback(
            model=model,
            contents=retry_contents,
            config_kwargs=retry_kwargs,
        )
        if normalized_level is not None or max_output_tokens is not None:
            self._log_response_telemetry(model=model, response=retry_response)

        retry_raw_text = getattr(retry_response, "text", None) or ""
        try:
            parsed_retry, _ = self._parse_structured_response(retry_response, schema)
            return parsed_retry
        except ValidationError as retry_exc:
            salvaged = _salvage_truncated_list_output(retry_raw_text, schema)
            if salvaged is None:
                salvaged = _salvage_truncated_list_output(raw_text, schema)
            if salvaged is not None:
                logger.warning(
                    "Salvaged partial %s items from truncated JSON for model=%s.",
                    schema.__name__,
                    model,
                )
                return salvaged
            if initial_error is not None:
                raise retry_exc from initial_error
            raise

    def expand_area_query(
        self,
        area_name: str,
        description: str,
        existing_config: dict[str, Any],
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> AreaQueryPlan:
        """Expand a natural-language scientific area into search queries and filters."""
        system = resolve_prompt(prompts, "expand_area_query_system")
        task = resolve_prompt(prompts, "expand_area_query_task")
        prompt = (
            f"Scientific area name: {area_name}\n"
            f"Description: {description}\n"
            f"Existing query_config: {json.dumps(existing_config, ensure_ascii=False)}\n\n"
            f"{task}\n\n"
            "Return valid JSON matching the AreaQueryPlan schema."
        )
        return self._generate_structured(
            model=model or self.settings.gemini_triage_model,
            contents=prompt,
            schema=AreaQueryPlan,
            system_instruction=system,
            temperature=0.2,
        )

    def suggest_area_refinement(
        self,
        area_name: str,
        description: str,
        existing_config: dict[str, Any],
        seed_works: list[dict[str, Any]],
        p2_included_works: list[dict[str, Any]],
        excluded_works: list[dict[str, Any]],
        *,
        user_guidance: str | None = None,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> AreaRefinementOutput:
        """Propose non-destructive scope and query_config refinements from triage feedback."""
        system = resolve_prompt(prompts, "refine_area_scope_system")
        task = resolve_prompt(prompts, "refine_area_scope_task")

        def _format_feedback_work(w: dict[str, Any], *, include_reason: bool = False) -> str:
            title = str(w.get("title") or "Untitled").strip()
            pub = str(w.get("published_at") or "").strip()
            year = pub[:4] if len(pub) >= 4 else "n.d."
            raw_summary = str(w.get("abstract") or w.get("tldr") or "").strip()
            if len(raw_summary) > 350:
                raw_summary = raw_summary[:347].rstrip() + "..."
            parts = [f"- {title} ({year})"]
            if include_reason and w.get("exclude_reason"):
                parts.append(f"[exclude_reason: {w['exclude_reason']}]")
            if raw_summary:
                parts.append(f"— {raw_summary}")
            return " ".join(parts)

        seed_block = (
            "\n".join(_format_feedback_work(w) for w in seed_works[:20]) or "None provided."
        )
        p2_block = (
            "\n".join(_format_feedback_work(w) for w in p2_included_works[:20])
            or "None provided."
        )
        exc_block = (
            "\n".join(_format_feedback_work(w, include_reason=True) for w in excluded_works[:15])
            or "None provided."
        )

        active_config = {
            k: v
            for k, v in (existing_config or {}).items()
            if k not in {"pending_suggestions", "last_suggestion_fingerprint"}
        }
        guidance_block = (
            f"\nResearcher guidance:\n{user_guidance.strip()}\n"
            if user_guidance and user_guidance.strip()
            else ""
        )

        prompt = (
            f"Scientific area name: {area_name}\n"
            f"Current description: {description}\n"
            f"Current active query_config: {json.dumps(active_config, ensure_ascii=False)}\n"
            f"{guidance_block}\n"
            f"[TIER 1 · DEFINING — CORE ANCHOR] papers "
            f"(canonical intellectual base — showing up to 20 of {len(seed_works)}):\n"
            f"{seed_block}\n\n"
            f"[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers "
            f"(adjacent bridging works — showing up to 20 of {len(p2_included_works)}):\n"
            f"{p2_block}\n\n"
            f"[NEGATIVE BOUNDARY — EXCLUDED WORK] papers "
            f"(boundaries to avoid — showing up to 15 of {len(excluded_works)}):\n"
            f"{exc_block}\n\n"
            f"{task}\n\n"
            "Return valid JSON matching the AreaRefinementOutput schema."
        )
        return self._generate_structured(
            model=model or self.settings.gemini_triage_model,
            contents=prompt,
            schema=AreaRefinementOutput,
            system_instruction=system,
            temperature=0.25,
        )

    def generate_triage_card(
        self,
        area_name: str,
        area_description: str,
        work: NormalizedWork,
        channels: list[str],
        similar_included_titles: list[str],
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> TriageCardOutput:
        """Generate a fast mobile triage card (relevance score, TL;DR, rationale)."""
        system = resolve_prompt(prompts, "triage_card_system")
        task = resolve_prompt(prompts, "triage_card_task")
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
            f"{task}\n\n"
            "Return valid JSON matching the TriageCardOutput schema."
        )
        output = self._generate_structured(
            model=model or self.settings.gemini_triage_model,
            contents=prompt,
            schema=TriageCardOutput,
            system_instruction=system,
            temperature=0.1,
        )
        return output.model_copy(update={"relevance_score": _clamp_score(output.relevance_score)})

    def _build_source_contents(
        self,
        *,
        header: str,
        work: dict[str, Any],
        fulltext: FullTextResult,
        pdf_instruction: str,
        text_instruction: str,
    ) -> list[Any]:
        use_pdf_bytes = bool(
            fulltext.pdf_bytes and (fulltext.text is None or len(fulltext.text.strip()) < 500)
        )
        if use_pdf_bytes and fulltext.pdf_bytes is not None:
            return [
                types.Part.from_bytes(data=fulltext.pdf_bytes, mime_type="application/pdf"),
                header + pdf_instruction,
            ]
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
        return [header + source_block + "\n\n" + text_instruction]

    def analyze_paper(
        self,
        area_name: str,
        area_description: str,
        work: dict[str, Any],
        fulltext: FullTextResult,
        prior_papers: list[dict[str, Any]],
        active_questions: list[dict[str, Any]] | None = None,
        extraction_questions: list[dict[str, Any]] | None = None,
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> DeepAnalysisOutput:
        """Run deep structured synthesis on a paper relative to one scientific area."""
        system = resolve_prompt(prompts, "analyze_paper_system")
        task = resolve_prompt(prompts, "analyze_paper_task")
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
        questions_block = ""
        if active_questions:
            questions_summary = [
                {
                    "id": q.get("id"),
                    "question_text": q.get("question_text"),
                    "status": q.get("status"),
                    "rationale": q.get("rationale"),
                }
                for q in active_questions
            ]
            questions_block = (
                "Active scientific questions in this area (use exact id values when mutating):\n"
                f"{json.dumps(questions_summary, ensure_ascii=False)}\n\n"
            )
        extraction_block = ""
        if extraction_questions:
            ext_summary = [
                {
                    "question_id": q.get("id"),
                    "label": q.get("label") or q.get("key") or "",
                    "question_text": q.get("question_text") or "",
                }
                for q in extraction_questions
                if q.get("id")
            ]
            if ext_summary:
                extraction_block = (
                    "Per-area extraction questions to answer in question_answers "
                    "(use exact question_id values; answer each concisely in 1-3 sentences; "
                    'use confidence "not_stated" if the paper does not specify it; include a '
                    "brief verbatim evidence_quote when available):\n"
                    f"{json.dumps(ext_summary, ensure_ascii=False)}\n\n"
                )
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
            f"{questions_block}"
            f"{extraction_block}"
        )

        guardrail = (
            "Use ONLY exact provided work_id values for relations and exact provided question_id "
            "values for question_answers; do not fabricate IDs, statistics, or citations."
        )
        if not active_questions:
            guardrail += " Return an empty question_mutations list."

        contents = self._build_source_contents(
            header=header,
            work=work,
            fulltext=fulltext,
            pdf_instruction=(
                f"{task}\nAnalyze the attached PDF and return valid JSON matching "
                f"DeepAnalysisOutput. {guardrail}"
            ),
            text_instruction=(
                f"{task}\nReturn valid JSON matching DeepAnalysisOutput grounded strictly "
                f"in the text. {guardrail}"
            ),
        )

        output = self._generate_structured(
            model=model or self.settings.gemini_analysis_model,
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

    def backfill_extraction_answers(
        self,
        area_name: str,
        area_description: str,
        work: dict[str, Any],
        fulltext: FullTextResult,
        missing_questions: list[dict[str, Any]],
        analysis_summary: str | None = None,
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
    ) -> BackfillAnswersOutput:
        """Answer newly added extraction questions for an already-analyzed paper."""
        system = resolve_prompt(prompts, "backfill_extraction_system")
        task = resolve_prompt(prompts, "backfill_extraction_task")
        ext_summary = [
            {
                "question_id": q.get("id"),
                "label": q.get("label") or q.get("key") or "",
                "question_text": q.get("question_text") or "",
            }
            for q in missing_questions
            if q.get("id")
        ]
        summary_block = (
            f"Existing analysis summary (for quick orientation; verify against the paper):\n"
            f"{analysis_summary.strip()}\n\n"
            if analysis_summary and analysis_summary.strip()
            else ""
        )
        header = (
            f"Scientific area: {area_name}\n"
            f"Area description: {area_description}\n\n"
            f"Paper metadata:\n"
            f"- Title: {work.get('title')}\n"
            f"- Venue: {work.get('venue') or 'Unknown'}\n"
            f"- Published: {work.get('published_at') or 'Unknown'}\n"
            f"- DOI: {work.get('doi') or 'n/a'}\n"
            f"- Full-text source: {fulltext.source}\n\n"
            f"{summary_block}"
            "Extraction questions to answer (use exact question_id values):\n"
            f"{json.dumps(ext_summary, ensure_ascii=False)}\n\n"
        )
        guardrail = (
            "Use exact provided question_id values and return valid JSON matching "
            "BackfillAnswersOutput."
        )
        contents = self._build_source_contents(
            header=header,
            work=work,
            fulltext=fulltext,
            pdf_instruction=(
                f"{task}\nAnswer every extraction question from the attached PDF. {guardrail}"
            ),
            text_instruction=(
                f"{task}\nAnswer every extraction question grounded strictly in the text. "
                f"{guardrail}"
            ),
        )
        return self._generate_structured(
            model=model or self.settings.gemini_analysis_model,
            contents=contents,
            schema=BackfillAnswersOutput,
            system_instruction=system,
            temperature=0.1,
        )

    def synthesize_area(
        self,
        area_name: str,
        area_description: str,
        seed_papers: list[dict[str, Any]],
        priority2_papers: list[dict[str, Any]],
        synthesis_questions: list[dict[str, Any]],
        active_frontier_questions: list[dict[str, Any]],
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
        thinking_level: str | None = None,
        paper_relations: list[dict[str, Any]] | None = None,
    ) -> AreaSynthesisBatchOutput:
        """Synthesize area-wide decomposition prioritizing T1 anchors over T2 bridging papers."""
        system = resolve_prompt(prompts, "synthesize_area_system")
        task = resolve_prompt(prompts, "synthesize_area_task")

        p1_block = [
            _format_synthesis_paper(p, "[TIER 1 · DEFINING — CORE ANCHOR]") for p in seed_papers
        ]
        p2_block = [
            _format_synthesis_paper(p, "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]")
            for p in priority2_papers
        ]
        frontier_summary = [
            {
                "id": q.get("id"),
                "question_text": q.get("question_text"),
                "status": q.get("status"),
                "rationale": q.get("rationale"),
            }
            for q in active_frontier_questions
        ]
        synth_summary = [
            {
                "question_id": q.get("id"),
                **({"key": q.get("key")} if q.get("key") else {}),
                "question_text": q.get("question_text"),
            }
            for q in synthesis_questions
            if q.get("id")
        ]
        relations_block = ""
        if paper_relations:
            formatted_rels = [
                {
                    "source_work_id": r.get("source_work_id"),
                    "target_work_id": r.get("target_work_id"),
                    "relation_type": r.get("relation_type"),
                    "explanation": r.get("explanation"),
                }
                for r in paper_relations
            ]
            relations_block = (
                f"Inter-paper relations ({len(formatted_rels)} edges):\n"
                f"{json.dumps(formatted_rels, ensure_ascii=False)}\n\n"
            )

        prompt = (
            f"Scientific area: {area_name}\n"
            f"Area description: {area_description}\n\n"
            f"[TIER 1 · DEFINING — CORE ANCHOR] Papers (PRIMARY SOURCE — {len(p1_block)} papers):\n"
            f"{json.dumps(p1_block, ensure_ascii=False)}\n\n"
            f"[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] Papers "
            f"(BRIDGING CONTEXT — {len(p2_block)} papers):\n"
            f"{json.dumps(p2_block, ensure_ascii=False)}\n\n"
            f"{relations_block}"
            f"Living frontier scientific questions in this area:\n"
            f"{json.dumps(frontier_summary, ensure_ascii=False)}\n\n"
            f"Synthesis questions to answer:\n"
            f"{json.dumps(synth_summary, ensure_ascii=False)}\n\n"
            f"{task}\n\n"
            "Structural requirements: Return valid JSON matching AreaSynthesisBatchOutput. "
            "Copy each exact question_id UUID string (without brackets) into "
            "answers[].question_id, embed inline [<work_id>] UUID tags immediately after "
            "factual claims, and include in cited_work_ids ONLY exact work_id values from "
            "the provided papers."
        )
        effective_model = (
            model
            or getattr(self.settings, "gemini_synthesis_model", None)
            or self.settings.gemini_analysis_model
        )
        return self._generate_structured(
            model=effective_model,
            contents=prompt,
            schema=AreaSynthesisBatchOutput,
            system_instruction=system,
            temperature=0.2,
            thinking_level=thinking_level,
            max_output_tokens=_SYNTHESIS_MAX_OUTPUT_TOKENS,
        )

    def synthesize_frontier_questions(
        self,
        area_name: str,
        area_description: str,
        seed_papers: list[dict[str, Any]],
        priority2_papers: list[dict[str, Any]],
        active_frontier_questions: list[dict[str, Any]],
        *,
        model: str | None = None,
        prompts: dict[str, str] | None = None,
        thinking_level: str | None = None,
        paper_relations: list[dict[str, Any]] | None = None,
        area_decomposition_markdown: str | None = None,
        question_horizon: str | None = None,
        frontier_constraints: list[str] | None = None,
        pinned_examples: list[dict[str, Any]] | None = None,
        dismissed_boundaries: list[dict[str, Any]] | None = None,
        excluded_boundary_papers: list[dict[str, Any]] | None = None,
        duplicate_pairs: list[dict[str, Any]] | None = None,
        pareto_hull_summary: dict[str, Any] | None = None,
    ) -> FrontierSynthesisOutput:
        """Synthesize living frontier DAG mutations and Pareto bridges from the area corpus."""
        system = resolve_prompt(prompts, "synthesize_frontier_system")
        task = resolve_prompt(prompts, "synthesize_frontier_task")

        p1_block = [
            _format_synthesis_paper(p, "[TIER 1 · DEFINING — CORE ANCHOR]") for p in seed_papers
        ]
        p2_block = [
            _format_synthesis_paper(p, "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]")
            for p in priority2_papers
        ]
        frontier_summary = [
            {
                k: v
                for k, v in {
                    "id": q.get("id"),
                    "question_text": q.get("question_text"),
                    "status": q.get("status"),
                    "momentum_score": q.get("momentum_score"),
                    "rationale": q.get("rationale"),
                    "archetype": q.get("archetype"),
                    "tier_profile": q.get("tier_profile"),
                    "impact_score": q.get("impact_score"),
                    "feasibility_score": q.get("feasibility_score"),
                    "is_pinned": q.get("is_pinned"),
                    "first_wedge": q.get("first_wedge"),
                    "unlock_summary": q.get("unlock_summary"),
                    "researcher_note": q.get("researcher_note"),
                    "bridge_recipe": q.get("bridge_recipe"),
                }.items()
                if v is not None
            }
            for q in active_frontier_questions
        ]

        sections: list[str] = [
            f"Scientific area: {area_name}\nArea description: {area_description}",
        ]
        if question_horizon:
            sections.append(f"Question horizon calibration: {question_horizon}")
        if frontier_constraints:
            sections.append(
                f"Researcher frontier_constraints:\n"
                f"{json.dumps(frontier_constraints, ensure_ascii=False)}"
            )
        if area_decomposition_markdown and area_decomposition_markdown.strip():
            sections.append(
                f"Stage 1 Area Decomposition Monograph:\n{area_decomposition_markdown.strip()}"
            )
        sections.append(
            f"[TIER 1 · DEFINING — CORE ANCHOR] Papers (PRIMARY SOURCE — {len(p1_block)} papers):\n"
            f"{json.dumps(p1_block, ensure_ascii=False)}"
        )
        sections.append(
            f"[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] Papers "
            f"(BRIDGING CONTEXT — {len(p2_block)} papers):\n"
            f"{json.dumps(p2_block, ensure_ascii=False)}"
        )
        if paper_relations:
            formatted_rels = [
                {
                    "source_work_id": r.get("source_work_id"),
                    "target_work_id": r.get("target_work_id"),
                    "relation_type": r.get("relation_type"),
                    "explanation": r.get("explanation"),
                }
                for r in paper_relations
            ]
            sections.append(
                f"Inter-paper relations ({len(formatted_rels)} edges):\n"
                f"{json.dumps(formatted_rels, ensure_ascii=False)}"
            )
        sections.append(
            f"Existing active frontier scientific questions:\n"
            f"{json.dumps(frontier_summary, ensure_ascii=False)}"
        )
        if pareto_hull_summary:
            sections.append(
                f"Current Pareto frontier hull summary:\n"
                f"{json.dumps(pareto_hull_summary, ensure_ascii=False)}"
            )
        if duplicate_pairs:
            sections.append(
                f"High-cosine duplicate merge candidates (cos >= 0.80):\n"
                f"{json.dumps(duplicate_pairs, ensure_ascii=False)}"
            )
        if pinned_examples:
            sections.append(
                f"Researcher-pinned exemplar questions (match style/rigor; do NOT archive or "
                f"merge two pinned questions):\n"
                f"{json.dumps(pinned_examples, ensure_ascii=False)}"
            )
        if dismissed_boundaries:
            sections.append(
                f"Dismissed questions & boundary_reason (avoid regenerating similar scope):\n"
                f"{json.dumps(dismissed_boundaries, ensure_ascii=False)}"
            )
        if excluded_boundary_papers:
            sections.append(
                f"[NEGATIVE BOUNDARY — EXCLUDED WORK] manually excluded papers:\n"
                f"{json.dumps(excluded_boundary_papers, ensure_ascii=False)}"
            )
        sections.append(
            f"{task}\n\n"
            "Structural requirements: Return valid JSON matching FrontierSynthesisOutput with "
            "question_mutations. For updates (refine, add_evidence, partially_address, resolve, "
            "branch, split, archive), use the EXACT existing id value as question_id. For merge, "
            "provide source_question_ids (>=2). For bridge, provide 2 active parent_question_ids "
            "and a non-empty bridge_recipe {t1_chassis, t2_intrusion, dropped_leap}. For split, "
            "provide children (>=2). Set supporting_work_id and evidence_links[].work_id ONLY to "
            "exact work_id values from the provided papers. Never fabricate IDs, claims, or "
            "citations."
        )

        prompt = "\n\n".join(sections)
        effective_model = (
            model
            or getattr(self.settings, "gemini_frontier_model", None)
            or getattr(self.settings, "gemini_synthesis_model", None)
            or self.settings.gemini_analysis_model
        )
        return self._generate_structured(
            model=effective_model,
            contents=prompt,
            schema=FrontierSynthesisOutput,
            system_instruction=system,
            temperature=0.2,
            thinking_level=thinking_level,
            max_output_tokens=_SYNTHESIS_MAX_OUTPUT_TOKENS,
        )
