-- Expand paper-fulltext storage RLS policies for both paper.pdf and fulltext.md,
-- update attach_manual_fulltext to accept an optional p_source without creating
-- an ambiguous overload, and add institutional proxy settings JSONB to
-- public.user_llm_settings.

-- 1. Storage RLS policies for bucket 'paper-fulltext'
-- Upsert requires SELECT + INSERT + UPDATE policies.
drop policy if exists "Users read fulltext PDFs for their area works" on storage.objects;
create policy "Users read fulltext PDFs for their area works"
  on storage.objects
  for select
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

drop policy if exists "Users upload fulltext PDFs for their area works" on storage.objects;
create policy "Users upload fulltext PDFs for their area works"
  on storage.objects
  for insert
  to authenticated
  with check (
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

drop policy if exists "Users update fulltext PDFs for their area works" on storage.objects;
create policy "Users update fulltext PDFs for their area works"
  on storage.objects
  for update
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
  )
  with check (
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

-- 2. Replace attach_manual_fulltext without overload ambiguity
drop function if exists public.attach_manual_fulltext(uuid, uuid, text);

create or replace function public.attach_manual_fulltext(
  p_area_id uuid,
  p_work_id uuid,
  p_storage_path text,
  p_source text default 'manual_upload'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_pdf_path text := 'works/' || p_work_id::text || '/paper.pdf';
  v_md_path text := 'works/' || p_work_id::text || '/fulltext.md';
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if p_storage_path not in (v_pdf_path, v_md_path) then
    raise exception 'Invalid storage path for work %', p_work_id using errcode = '22023';
  end if;

  if p_source not in (
    'manual_upload',
    'bibsam_institutional',
    'oa_pdf',
    'epmc_xml',
    'arxiv_src'
  ) then
    raise exception 'Invalid fulltext source: %', p_source using errcode = '22023';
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
  set fulltext_source = p_source,
      fulltext_storage_path = p_storage_path,
      updated_at = pg_catalog.now()
  where id = p_work_id;

  insert into public.paper_analyses (area_id, work_id, status)
  values (p_area_id, p_work_id, 'queued')
  on conflict (area_id, work_id) do update
    set status = 'queued',
        error_message = null,
        updated_at = pg_catalog.now();
end;
$$;

revoke execute on function public.attach_manual_fulltext(uuid, uuid, text, text)
  from public, anon;
grant execute on function public.attach_manual_fulltext(uuid, uuid, text, text)
  to authenticated, service_role;

-- 3. Add non-secret institutional proxy preferences column to user_llm_settings
alter table public.user_llm_settings
  add column if not exists institutional jsonb not null default '{}'::jsonb;
