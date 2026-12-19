-- Initial schema for skim.sci
-- Designed for per-area independent scanning/analysis, single-user first with
-- user_id + RLS baked in, 768-dim pgvector embeddings, and future Bibsam
-- institutional full-text + frontier visualization support.

-- Extensions
create extension if not exists pgcrypto with schema extensions;
create extension if not exists vector with schema extensions;

-- Utility trigger to keep updated_at current
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

-- 1. User-defined scientific areas (processed independently)
create table public.scientific_areas (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  description text not null,
  query_config jsonb not null default '{}'::jsonb,
  scan_enabled boolean not null default true,
  last_scanned_at timestamptz,
  preference_embedding extensions.vector(768),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 2. Per-area daily discovery run log
create table public.area_scan_runs (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  status text not null default 'running'
    check (status in ('running', 'completed', 'failed')),
  candidates_found integer not null default 0,
  candidates_added integer not null default 0,
  error_message text,
  stats jsonb not null default '{}'::jsonb
);

-- 3. Canonical deduplicated paper cache (full-text blobs live in Storage)
create table public.works (
  id uuid primary key default gen_random_uuid(),
  doi text unique,
  arxiv_id text unique,
  pmid text unique,
  openalex_id text unique,
  s2_paper_id text unique,
  title_fingerprint text,
  title text not null,
  abstract text,
  authors jsonb not null default '[]'::jsonb,
  venue text,
  published_at date,
  oa_url text,
  fulltext_source text not null default 'none'
    check (fulltext_source in (
      'none',
      'epmc_xml',
      'arxiv_src',
      'oa_pdf',
      'manual_upload',
      'bibsam_institutional'
    )),
  fulltext_storage_path text,
  embedding extensions.vector(768),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 4. Per-area discovered/seed papers and swipe triage decisions
create table public.area_candidates (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  work_id uuid not null references public.works(id) on delete cascade,
  scan_run_id uuid references public.area_scan_runs(id) on delete set null,
  is_seed boolean not null default false,
  discovery_channels text[] not null default '{}',
  relevance_score real,
  match_rationale text,
  tldr text,
  decision text not null default 'pending'
    check (decision in ('pending', 'included', 'excluded', 'deferred')),
  exclude_reason text,
  decided_at timestamptz,
  discovered_at timestamptz not null default now(),
  unique (area_id, work_id)
);

-- 5. Per-area deep analysis of included papers
create table public.paper_analyses (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  work_id uuid not null references public.works(id) on delete cascade,
  status text not null default 'queued'
    check (status in ('queued', 'processing', 'completed', 'failed')),
  analysis_depth text not null default 'abstract_only'
    check (analysis_depth in ('full_text', 'abstract_only')),
  main_findings_summary text,
  findings_structured jsonb not null default '{}'::jsonb,
  frontier_movement_summary text,
  methods_tags text[] not null default '{}',
  datasets_tags text[] not null default '{}',
  novelty_score real,
  model_used text,
  error_message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (area_id, work_id)
);

-- 6. Per-area directed frontier lineage graph
create table public.paper_relations (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  source_work_id uuid not null references public.works(id) on delete cascade,
  target_work_id uuid not null references public.works(id) on delete cascade,
  relation_type text not null
    check (relation_type in (
      'extends',
      'contradicts',
      'replicates',
      'borrows_method',
      'opens_new_branch',
      'supersedes',
      'related'
    )),
  similarity_score real,
  explanation text not null,
  created_at timestamptz not null default now(),
  unique (area_id, source_work_id, target_work_id, relation_type),
  check (source_work_id <> target_work_id)
);

-- 7. Per-area living scientific questions
create table public.scientific_questions (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  question_text text not null,
  rationale text,
  status text not null default 'open'
    check (status in ('open', 'active', 'partially_addressed', 'resolved', 'archived')),
  momentum_score real not null default 0,
  embedding extensions.vector(768),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 8. Append-only question evolution log (for future timeline visualization)
create table public.question_events (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.scientific_questions(id) on delete cascade,
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  work_id uuid references public.works(id) on delete set null,
  event_type text not null
    check (event_type in (
      'created',
      'refined',
      'evidence_added',
      'partially_addressed',
      'resolved',
      'branched',
      'merged',
      'archived'
    )),
  summary text not null,
  previous_text text,
  new_text text,
  created_at timestamptz not null default now()
);

-- Indexes
create index idx_works_embedding_hnsw
  on public.works using hnsw (embedding extensions.vector_cosine_ops);

create index idx_works_title_fingerprint
  on public.works (title_fingerprint);

create index idx_area_candidates_queue
  on public.area_candidates (area_id, decision, discovered_at desc);

create index idx_area_scan_runs_area
  on public.area_scan_runs (area_id, started_at desc);

create index idx_paper_analyses_area_status
  on public.paper_analyses (area_id, status);

create index idx_paper_relations_source
  on public.paper_relations (area_id, source_work_id);

create index idx_paper_relations_target
  on public.paper_relations (area_id, target_work_id);

create index idx_scientific_questions_area_status
  on public.scientific_questions (area_id, status);

create index idx_question_events_area_time
  on public.question_events (area_id, created_at desc);

-- Foreign-key covering indexes
create index idx_scientific_areas_user_id
  on public.scientific_areas (user_id);

create index idx_area_candidates_work_id
  on public.area_candidates (work_id);

create index idx_area_candidates_scan_run_id
  on public.area_candidates (scan_run_id);

create index idx_paper_analyses_work_id
  on public.paper_analyses (work_id);

create index idx_paper_relations_source_work
  on public.paper_relations (source_work_id);

create index idx_paper_relations_target_work
  on public.paper_relations (target_work_id);

create index idx_question_events_question_id
  on public.question_events (question_id);

create index idx_question_events_work_id
  on public.question_events (work_id);

-- updated_at triggers
create trigger set_scientific_areas_updated_at
  before update on public.scientific_areas
  for each row execute function public.set_updated_at();

create trigger set_works_updated_at
  before update on public.works
  for each row execute function public.set_updated_at();

create trigger set_paper_analyses_updated_at
  before update on public.paper_analyses
  for each row execute function public.set_updated_at();

create trigger set_scientific_questions_updated_at
  before update on public.scientific_questions
  for each row execute function public.set_updated_at();

-- Row Level Security (RLS)
alter table public.scientific_areas enable row level security;
alter table public.area_scan_runs enable row level security;
alter table public.works enable row level security;
alter table public.area_candidates enable row level security;
alter table public.paper_analyses enable row level security;
alter table public.paper_relations enable row level security;
alter table public.scientific_questions enable row level security;
alter table public.question_events enable row level security;

-- scientific_areas: owner has full access
create policy "Users manage their own scientific areas"
  on public.scientific_areas
  for all
  to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- works: authenticated users can read canonical metadata; backend worker writes via service_role
create policy "Authenticated users can read works"
  on public.works
  for select
  to authenticated
  using (true);

-- area_scan_runs: access scoped by owning scientific_area
create policy "Users manage scan runs for their areas"
  on public.area_scan_runs
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_scan_runs.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_scan_runs.area_id
        and sa.user_id = (select auth.uid())
    )
  );

-- area_candidates: access scoped by owning scientific_area
create policy "Users manage candidates for their areas"
  on public.area_candidates
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_candidates.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_candidates.area_id
        and sa.user_id = (select auth.uid())
    )
  );

-- paper_analyses: access scoped by owning scientific_area
create policy "Users manage analyses for their areas"
  on public.paper_analyses
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = paper_analyses.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = paper_analyses.area_id
        and sa.user_id = (select auth.uid())
    )
  );

-- paper_relations: access scoped by owning scientific_area
create policy "Users manage relations for their areas"
  on public.paper_relations
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = paper_relations.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = paper_relations.area_id
        and sa.user_id = (select auth.uid())
    )
  );

-- scientific_questions: access scoped by owning scientific_area
create policy "Users manage questions for their areas"
  on public.scientific_questions
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = scientific_questions.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = scientific_questions.area_id
        and sa.user_id = (select auth.uid())
    )
  );

-- question_events: access scoped by owning scientific_area
create policy "Users manage question events for their areas"
  on public.question_events
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = question_events.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = question_events.area_id
        and sa.user_id = (select auth.uid())
    )
  );

-- Private storage bucket for PDFs and parsed full-text Markdown.
-- Backend Cloud Run workers read/write via service_role and issue signed URLs when needed.
insert into storage.buckets (id, name, public)
values ('paper-fulltext', 'paper-fulltext', false)
on conflict (id) do nothing;
