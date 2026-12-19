# skim.sci Architecture

## Core Principles

1. **Per-area isolation**: Every user-defined scientific area is processed independently — separate daily scan runs (`area_scan_runs`), preference embeddings (`scientific_areas.preference_embedding`), triage decisions (`area_candidates`), deep analyses (`paper_analyses`), directed lineage edges (`paper_relations`), and living research questions (`scientific_questions` / `question_events`).
2. **Canonical paper cache**: Paper metadata, deduplication identifiers (DOI, arXiv ID, PMID, OpenAlex ID, Semantic Scholar ID), embeddings, and full-text storage references live once in `public.works` so papers appearing in multiple areas are not re-fetched or re-parsed unnecessarily.
3. **Single-user first, multi-user ready**: Every area belongs to `user_id` (`auth.users`) with Row Level Security (RLS) enabled on all tables from day one.

## System Flow

```text
User defines Scientific Areas (natural-language description + optional seeds)
        │
        ▼  (Daily Cloud Scheduler → Google Cloud Run per area)
Hybrid Discovery Pipeline
  • Channel A: Area queries (OpenAlex + arXiv / bioRxiv / Europe PMC)
  • Channel B: Citation expansion (new works citing included papers in the area)
  • Channel C: Semantic recommendations (Semantic Scholar Recs + pgvector centroid)
  • Deduplicate → Rank → Fast LLM TL;DR & match rationale → area_candidates
        │
        ▼  (Supabase Realtime / offline-first SQLite sync)
Flutter Client (iOS, Android, Windows binary, Web)
  • Mobile: Swipe Right (Include) / Left (Exclude) / Up (Defer) + Undo
  • Windows/Web: Keyboard triage + split reading view
        │
        ▼  (On "included" → Cloud Tasks async job)
Deep Analysis Engine (Cloud Run worker)
  • Full-text acquisition cascade (pluggable FullTextProvider interface)
  • Context retrieval: top-K prior included papers + current active questions
  • Structured JSON synthesis:
      1. Main findings (grounded quotes, methods, datasets, limitations)
      2. Similarities & frontier movement + typed edges → paper_relations
      3. Atomic question mutations → scientific_questions + question_events
```

## Full-Text Acquisition Cascade & Future Bibsam Hook

The backend will expose a pluggable `FullTextProvider` chain ordered by fidelity and availability:

1. `epmc_xml` — Structured JATS XML from Europe PMC / PMC.
2. `arxiv_src` — Native LaTeX/HTML/PDF from arXiv.
3. `oa_pdf` — Open-access PDF resolved via Unpaywall, OpenAlex, or bioRxiv/medRxiv (parsed via PyMuPDF4LLM, escalating complex multi-column/table PDFs to Docling).
4. `bibsam_institutional` *(future phase)* — Reserved hook in `works.fulltext_source` for Swedish Bibsam consortium institutional publisher access (e.g., authorized institutional API/TDM endpoints or user-assisted authenticated fetch respecting publisher terms).
5. `manual_upload` — User uploads a PDF to the private `paper-fulltext` Supabase Storage bucket to upgrade an `abstract_only` analysis to `full_text`.
6. `none` — Fallback to `abstract_only` analysis (explicitly badged in the UI).

## Scientific Question Evolution

Instead of rewriting the entire question list on every paper (which causes drift), the analyzer emits atomic mutations linked to the triggering `work_id`:
`created`, `refined`, `evidence_added`, `partially_addressed`, `resolved`, `branched`, `merged`, `archived`.
Every mutation is appended to `public.question_events` to preserve history for future timeline visualizations.

## Frontier Visualization Readiness

The schema stores the primitives needed for future frontier visualization without re-analyzing papers:
- `works.embedding` (`vector(768)`) for semantic projection / drift maps (e.g., UMAP over `published_at`).
- `paper_relations` (`extends`, `contradicts`, `replicates`, `borrows_method`, `opens_new_branch`, `supersedes`, `related`) for directed lineage DAGs.
- `scientific_questions` + `question_events` for question-momentum timelines.

## Supabase Free Tier Storage Budget

To stay comfortably within Supabase Free tier limits (500 MB Postgres database, 1 GB Storage, 50 MB max file upload) during early phases:
- Embeddings use **`vector(768)`** (half the footprint of 1536-dim and a quarter of 3072-dim vectors) with HNSW cosine indexes.
- Raw PDFs and parsed full-text Markdown are stored in the private **`paper-fulltext` Supabase Storage bucket** — never inside Postgres table rows.
- The daily Cloud Run scan naturally generates regular DB traffic, preventing the 7-day inactivity pause once scheduled.
