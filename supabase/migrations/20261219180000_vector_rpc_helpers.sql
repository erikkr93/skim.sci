-- Vector similarity RPC helpers for skim.sci
-- All embeddings are extensions.vector(768) in the extensions schema.
-- Functions use security invoker + empty search_path, so pgvector operators
-- MUST be schema-qualified via operator(extensions.<=>).

create or replace function public.match_area_included_works(
  p_area_id uuid,
  p_query_embedding extensions.vector(768),
  p_exclude_work_id uuid default null,
  p_match_count integer default 8
)
returns table (
  work_id uuid,
  title text,
  abstract text,
  published_at date,
  main_findings_summary text,
  frontier_movement_summary text,
  similarity double precision
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    w.id as work_id,
    w.title,
    w.abstract,
    w.published_at,
    pa.main_findings_summary,
    pa.frontier_movement_summary,
    (1 - (w.embedding operator(extensions.<=>) p_query_embedding))::double precision as similarity
  from public.area_candidates ac
  inner join public.works w
    on w.id = ac.work_id
  left join public.paper_analyses pa
    on pa.area_id = p_area_id
   and pa.work_id = w.id
  where ac.area_id = p_area_id
    and ac.decision = 'included'
    and w.embedding is not null
    and (p_exclude_work_id is null or w.id <> p_exclude_work_id)
  order by w.embedding operator(extensions.<=>) p_query_embedding asc
  limit p_match_count;
$$;

create or replace function public.match_area_questions(
  p_area_id uuid,
  p_query_embedding extensions.vector(768),
  p_match_count integer default 10
)
returns table (
  id uuid,
  question_text text,
  rationale text,
  status text,
  momentum_score real,
  similarity double precision
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    sq.id,
    sq.question_text,
    sq.rationale,
    sq.status,
    sq.momentum_score,
    (1 - (sq.embedding operator(extensions.<=>) p_query_embedding))::double precision as similarity
  from public.scientific_questions sq
  where sq.area_id = p_area_id
    and sq.embedding is not null
    and sq.status in ('open', 'active', 'partially_addressed')
  order by sq.embedding operator(extensions.<=>) p_query_embedding asc
  limit p_match_count;
$$;

-- Restrict RPC execution to authenticated users and service_role only.
revoke execute on function public.match_area_included_works(uuid, extensions.vector, uuid, integer)
  from public, anon;
grant execute on function public.match_area_included_works(uuid, extensions.vector, uuid, integer)
  to authenticated, service_role;

revoke execute on function public.match_area_questions(uuid, extensions.vector, integer)
  from public, anon;
grant execute on function public.match_area_questions(uuid, extensions.vector, integer)
  to authenticated, service_role;
