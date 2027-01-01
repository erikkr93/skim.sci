-- Add optional concise headline label for scientific_questions and persist
-- conservative full-text metadata match status on works.metadata.

alter table public.scientific_questions
  add column if not exists short_title text;

create or replace function public.record_work_fulltext_match(
  p_area_id uuid,
  p_work_id uuid,
  p_match jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.scientific_areas sa
    inner join public.area_candidates ac
      on ac.area_id = sa.id
    where sa.id = p_area_id
      and sa.user_id = v_user_id
      and ac.work_id = p_work_id
  ) then
    raise exception 'Area or work not accessible' using errcode = '42501';
  end if;

  if p_match is null
    or jsonb_typeof(p_match) <> 'object'
    or (p_match->>'status') is null
    or (p_match->>'status') not in ('matched', 'mismatch', 'unverified') then
    raise exception 'Invalid fulltext match payload' using errcode = '22023';
  end if;

  update public.works
  set metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('fulltext_match', p_match),
      updated_at = pg_catalog.now()
  where id = p_work_id;
end;
$$;

revoke execute on function public.record_work_fulltext_match(uuid, uuid, jsonb)
  from public, anon;
grant execute on function public.record_work_fulltext_match(uuid, uuid, jsonb)
  to authenticated, service_role;

create or replace function public.clear_work_fulltext(
  p_area_id uuid,
  p_work_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.scientific_areas sa
    inner join public.area_candidates ac
      on ac.area_id = sa.id
    where sa.id = p_area_id
      and sa.user_id = v_user_id
      and ac.work_id = p_work_id
  ) then
    raise exception 'Area or work not accessible' using errcode = '42501';
  end if;

  update public.works
  set fulltext_source = 'none',
      fulltext_storage_path = null,
      metadata = coalesce(metadata, '{}'::jsonb) - 'fulltext_match',
      updated_at = pg_catalog.now()
  where id = p_work_id;

  -- Across caller-owned areas containing this work:
  -- 1. If a completed/existing summary was generated from full text, reset
  --    depth to abstract_only and queue re-analysis.
  -- 2. If a wrong upload was removed before re-analysis ran (queued +
  --    abstract_only + existing main_findings_summary), restore completed.
  update public.paper_analyses pa
  set status = case
        when pa.analysis_depth = 'full_text' then 'queued'
        when pa.status = 'queued'
          and pa.analysis_depth = 'abstract_only'
          and pa.main_findings_summary is not null then 'completed'
        else pa.status
      end,
      analysis_depth = case
        when pa.analysis_depth = 'full_text' then 'abstract_only'
        else pa.analysis_depth
      end,
      error_message = case
        when pa.analysis_depth = 'full_text' then null
        when pa.status = 'queued'
          and pa.analysis_depth = 'abstract_only'
          and pa.main_findings_summary is not null then null
        else pa.error_message
      end,
      updated_at = pg_catalog.now()
  where pa.work_id = p_work_id
    and exists (
      select 1
      from public.scientific_areas sa
      where sa.id = pa.area_id
        and sa.user_id = v_user_id
    )
    and (
      pa.analysis_depth = 'full_text'
      or (
        pa.status = 'queued'
        and pa.analysis_depth = 'abstract_only'
        and pa.main_findings_summary is not null
      )
    );
end;
$$;

revoke execute on function public.clear_work_fulltext(uuid, uuid)
  from public, anon;
grant execute on function public.clear_work_fulltext(uuid, uuid)
  to authenticated, service_role;
