-- Allow authenticated users to delete stored full-text files for their own
-- area works and atomically reset work metadata + paper_analyses state via RPC.

drop policy if exists "Users delete fulltext files for their area works" on storage.objects;
create policy "Users delete fulltext files for their area works"
  on storage.objects
  for delete
  to authenticated
  using (
    bucket_id = 'paper-fulltext'
    and exists (
      select 1
      from public.area_candidates ac
      inner join public.scientific_areas sa
        on sa.id = ac.area_id
      where sa.user_id = (select auth.uid())
        and storage.objects.name in (
          'works/' || ac.work_id::text || '/paper.pdf',
          'works/' || ac.work_id::text || '/fulltext.md'
        )
    )
  );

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
