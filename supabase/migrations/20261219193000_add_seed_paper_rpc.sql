-- Enable authenticated users to manually add seed papers (by DOI or arXiv ID)
-- to a scientific area they own. public.works is SELECT-only for authenticated
-- users, so this RPC runs as tightly guarded security definer.

create or replace function public.add_seed_paper(
  p_area_id uuid,
  p_doi text default null,
  p_arxiv_id text default null,
  p_title text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_doi text;
  v_arxiv text;
  v_work_id uuid;
  v_title text;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.scientific_areas
    where id = p_area_id
      and user_id = v_user_id
  ) then
    raise exception 'Scientific area not accessible' using errcode = '42501';
  end if;

  v_doi := nullif(
    pg_catalog.btrim(
      pg_catalog.regexp_replace(
        pg_catalog.lower(pg_catalog.btrim(coalesce(p_doi, ''))),
        '^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)',
        ''
      )
    ),
    ''
  );

  v_arxiv := nullif(
    pg_catalog.lower(
      pg_catalog.btrim(
        pg_catalog.regexp_replace(
          pg_catalog.regexp_replace(
            pg_catalog.regexp_replace(
              pg_catalog.btrim(coalesce(p_arxiv_id, '')),
              '^(?:https?://arxiv\.org/(?:abs|pdf)/|arxiv:\s*)',
              '',
              'i'
            ),
            '\.pdf$',
            '',
            'i'
          ),
          'v\d+$',
          '',
          'i'
        )
      )
    ),
    ''
  );

  if v_doi is null and v_arxiv is null then
    raise exception 'At least one of p_doi or p_arxiv_id is required'
      using errcode = '22023';
  end if;

  if v_doi is not null then
    select id
      into v_work_id
      from public.works
     where doi = v_doi
     limit 1;
  end if;

  if v_work_id is null and v_arxiv is not null then
    select id
      into v_work_id
      from public.works
     where arxiv_id = v_arxiv
     limit 1;
  end if;

  if v_work_id is null then
    v_title := coalesce(
      nullif(pg_catalog.btrim(p_title), ''),
      'Seed paper (' || coalesce(v_doi, v_arxiv) || ')'
    );
    insert into public.works (doi, arxiv_id, title)
    values (v_doi, v_arxiv, v_title)
    returning id into v_work_id;
  end if;

  insert into public.area_candidates (
    area_id,
    work_id,
    is_seed,
    discovery_channels,
    match_rationale,
    decision,
    decided_at
  )
  values (
    p_area_id,
    v_work_id,
    true,
    array['seed']::text[],
    'Added manually as a seed paper',
    'included',
    pg_catalog.now()
  )
  on conflict (area_id, work_id) do update
    set is_seed = true,
        decision = 'included',
        decided_at = coalesce(public.area_candidates.decided_at, pg_catalog.now()),
        discovery_channels = case
          when 'seed' = any(public.area_candidates.discovery_channels)
            then public.area_candidates.discovery_channels
          else pg_catalog.array_append(public.area_candidates.discovery_channels, 'seed')
        end;

  insert into public.paper_analyses (area_id, work_id, status)
  values (p_area_id, v_work_id, 'queued')
  on conflict (area_id, work_id) do nothing;

  return v_work_id;
end;
$$;

revoke execute on function public.add_seed_paper(uuid, text, text, text)
  from public, anon;
grant execute on function public.add_seed_paper(uuid, text, text, text)
  to authenticated, service_role;
