# skim.sci

Daily scientific literature discovery, swipe triage, deep synthesis, and living research-question tracking across user-defined scientific areas.

## Locked-In Stack

- **Client**: Flutter (`client/`) — iOS, Android, Windows desktop binary, and Web.
- **Backend / Workers**: Python FastAPI (`backend/`) on Google Cloud Run, triggered by Cloud Scheduler and Cloud Tasks.
- **Database, Auth & Storage**: Supabase (`supabase/`) — PostgreSQL + `pgvector` (768-dim), Auth, Storage, and Realtime.
- **Design Scope**: Single-user first (with `user_id` + RLS baked in for clean evolution). Each scientific area is scanned, embedded, analyzed, and evolved independently.

## Repository Layout

```text
skim.sci/
├── backend/              # Python FastAPI service & Cloud Run workers
│   ├── app/main.py
│   ├── Dockerfile
│   └── pyproject.toml
├── client/               # Flutter app (to be scaffolded in Phase 2)
│   └── README.md
├── docs/
│   └── architecture.md   # Technical architecture & future Bibsam / viz hooks
├── supabase/
│   ├── config.toml
│   ├── seed.sql
│   └── migrations/
│       └── 20261219000000_initial_schema.sql
├── .env.example
└── .gitignore
```

## Connecting GitHub & Supabase

1. Push this repo to GitHub (e.g., `https://github.com/erikkr93/skim.sci.git`).
2. Create a Supabase project (the **Free** tier is sufficient to start for a single user).
3. Apply [`supabase/migrations/20261219000000_initial_schema.sql`](supabase/migrations/20261219000000_initial_schema.sql):
   - **Quickest on Free tier**: Paste and run the migration SQL in the Supabase Dashboard → SQL Editor.
   - **Automated via CLI / GitHub Actions**: Use `supabase db push` (note that Supabase's native GitHub *Branching* integration requires a Pro plan).

## Roadmap

- **Phase 0**: Repo scaffold, Supabase schema + `pgvector`, CI foundation *(current)*.
- **Phase 1**: Per-area daily discovery pipeline (OpenAlex, arXiv/bioRxiv/EPMC, Semantic Scholar recs/citations, deduplication, TL;DR cards).
- **Phase 2**: Flutter app (area management, offline-first swipe deck on mobile, keyboard triage on Windows).
- **Phase 3**: Async deep analysis on included papers (full-text cascade, frontier delta + lineage edges, atomic scientific question updates).
- **Phase 4**: Frontier visualization and future Bibsam (Sweden) institutional full-text provider.

See [`docs/architecture.md`](docs/architecture.md) for details.
