-- Enable secure manual PDF uploads from authenticated clients to paper-fulltext
-- and atomic metadata registration + analysis re-queuing.

-- Storage RLS policies for bucket 'paper-fulltext'
-- Upsert requires SELECT + INSERT + UPDATE policies.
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
        and storage.objects.name = 'works/' || ac.work_id::text || '/paper.pdf'
    )
  );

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
        and storage.objects.name = 'works/' || ac.work_id::text || '/paper.pdf'
    )
  );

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
        and storage.objects.name = 'works/' || ac.work_id::text || '/paper.pdf'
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
        and storage.objects.name = 'works/' || ac.work_id::text || '/paper.pdf'
    )
  );

-- RPC to record a manually uploaded PDF on public.works (which is SELECT-only
-- for authenticated users) and queue re-analysis for the owning area.
-- Strictly validates auth.uid() ownership and exact canonical storage path.
create or replace function public.attach_manual_fulltext(
  p_area_id uuid,
  p_work_id uuid,
  p_storage_path text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_expected_path text := 'works/' || p_work_id::text || '/paper.pdf';
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if p_storage_path is distinct from v_expected_path then
    raise exception 'Invalid storage path for work %', p_work_id using errcode = '22023';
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
  set fulltext_source = 'manual_upload',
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

revoke execute on function public.attach_manual_fulltext(uuid, uuid, text)
  from public, anon;
grant execute on function public.attach_manual_fulltext(uuid, uuid, text)
  to authenticated, service_role;
