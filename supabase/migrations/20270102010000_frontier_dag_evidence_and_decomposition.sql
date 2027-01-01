-- Additive Phase 2 migration: Frontier Lineage DAG, question_evidence hindsight table,
-- v2 scientific_questions scoring/bridge metadata, and 4 canonical Area Decomposition sections.
-- Non-destructive: preserves all existing rows across every table.

-- ============================================================================
-- 1. Expand status & event_type check constraints
-- ============================================================================

alter table public.scientific_questions
  drop constraint if exists scientific_questions_status_check;

alter table public.scientific_questions
  add constraint scientific_questions_status_check
  check (status in (
    'open',
    'active',
    'partially_addressed',
    'resolved',
    'split',
    'merged',
    'dismissed',
    'archived'
  ));

alter table public.question_events
  drop constraint if exists question_events_event_type_check;

alter table public.question_events
  add constraint question_events_event_type_check
  check (event_type in (
    'created',
    'refined',
    'evidence_added',
    'partially_addressed',
    'resolved',
    'branched',
    'split',
    'merged',
    'bridged',
    'pinned',
    'unpinned',
    'dismissed',
    'note_updated',
    'archived'
  ));

-- ============================================================================
-- 2. Extend public.scientific_questions with v2 metadata & partial active index
-- ============================================================================

alter table public.scientific_questions
  add column if not exists archetype text
    check (archetype in (
      'foundational_gap',
      'contradiction_resolution',
      'method_transfer',
      'scaling_hypothesis',
      'assay_benchmark',
      'pareto_bridge'
    )),
  add column if not exists tier_profile text
    check (tier_profile in ('t1_core', 't1_t2_bridge', 't2_outward')),
  add column if not exists impact_score smallint
    check (impact_score between 1 and 5),
  add column if not exists impact_rationale text,
  add column if not exists feasibility_score smallint
    check (feasibility_score between 1 and 5),
  add column if not exists feasibility_rationale text,
  add column if not exists unlock_summary text,
  add column if not exists first_wedge text,
  add column if not exists bridge_recipe jsonb,
  add column if not exists is_pinned boolean not null default false,
  add column if not exists researcher_note text,
  add column if not exists boundary_reason text;

create index if not exists idx_scientific_questions_area_active
  on public.scientific_questions (area_id, momentum_score desc)
  where status in ('open', 'active', 'partially_addressed');

-- ============================================================================
-- 3. Create public.question_lineage (Frontier DAG edges)
-- ============================================================================

create table if not exists public.question_lineage (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  parent_question_id uuid not null references public.scientific_questions(id) on delete cascade,
  child_question_id uuid not null references public.scientific_questions(id) on delete cascade,
  relation_type text not null check (relation_type in (
    'split_into',
    'branched_into',
    'merged_into',
    'bridged_into'
  )),
  rationale text,
  created_at timestamptz not null default now(),
  unique (parent_question_id, child_question_id),
  constraint question_lineage_no_self_edge check (parent_question_id <> child_question_id)
);

create index if not exists idx_question_lineage_area_id
  on public.question_lineage (area_id);

create index if not exists idx_question_lineage_parent_question_id
  on public.question_lineage (parent_question_id);

create index if not exists idx_question_lineage_child_question_id
  on public.question_lineage (child_question_id);

alter table public.question_lineage enable row level security;

drop policy if exists "Users manage question lineage for their areas"
  on public.question_lineage;

create policy "Users manage question lineage for their areas"
  on public.question_lineage
  for all
  to authenticated
  using (
    exists (
      select 1
      from public.scientific_areas sa
      where sa.id = question_lineage.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1
      from public.scientific_areas sa
      where sa.id = question_lineage.area_id
        and sa.user_id = (select auth.uid())
    )
    and exists (
      select 1
      from public.scientific_questions pq
      where pq.id = question_lineage.parent_question_id
        and pq.area_id = question_lineage.area_id
    )
    and exists (
      select 1
      from public.scientific_questions cq
      where cq.id = question_lineage.child_question_id
        and cq.area_id = question_lineage.area_id
    )
  );

revoke all privileges on table public.question_lineage from anon;
grant select, insert, update, delete on table public.question_lineage to authenticated;
grant all privileges on table public.question_lineage to service_role;

-- ============================================================================
-- 4. Create public.question_evidence & lossless backfill from question_events
-- ============================================================================

create table if not exists public.question_evidence (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.scientific_questions(id) on delete cascade,
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  work_id uuid not null references public.works(id) on delete cascade,
  evidence_role text not null check (evidence_role in (
    'motivates',
    'supports',
    'complicates',
    'contradicts',
    'method_enabler',
    'partially_addresses',
    'resolves'
  )),
  polarity text not null default 'supporting' check (polarity in (
    'supporting',
    'complicating',
    'contradicting',
    'neutral'
  )),
  confidence real not null default 0.8 check (confidence >= 0.0 and confidence <= 1.0),
  finding_note text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (question_id, work_id, evidence_role)
);

drop trigger if exists set_question_evidence_updated_at on public.question_evidence;
create trigger set_question_evidence_updated_at
  before update on public.question_evidence
  for each row execute function public.set_updated_at();

create index if not exists idx_question_evidence_area_id
  on public.question_evidence (area_id);

create index if not exists idx_question_evidence_question_id
  on public.question_evidence (question_id);

create index if not exists idx_question_evidence_work_id
  on public.question_evidence (work_id);

alter table public.question_evidence enable row level security;

drop policy if exists "Users manage question evidence for their areas"
  on public.question_evidence;

create policy "Users manage question evidence for their areas"
  on public.question_evidence
  for all
  to authenticated
  using (
    exists (
      select 1
      from public.scientific_areas sa
      where sa.id = question_evidence.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1
      from public.scientific_areas sa
      where sa.id = question_evidence.area_id
        and sa.user_id = (select auth.uid())
    )
    and exists (
      select 1
      from public.scientific_questions sq
      where sq.id = question_evidence.question_id
        and sq.area_id = question_evidence.area_id
    )
  );

revoke all privileges on table public.question_evidence from anon;
grant select, insert, update, delete on table public.question_evidence to authenticated;
grant all privileges on table public.question_evidence to service_role;

insert into public.question_evidence (
  question_id,
  area_id,
  work_id,
  evidence_role,
  polarity,
  finding_note,
  created_at
)
select
  qe.question_id,
  qe.area_id,
  qe.work_id,
  case qe.event_type
    when 'resolved' then 'resolves'
    when 'partially_addressed' then 'partially_addresses'
    when 'created' then 'motivates'
    else 'supports'
  end,
  'supporting',
  coalesce(nullif(btrim(qe.summary), ''), 'Historical evidence link'),
  qe.created_at
from public.question_events qe
where qe.work_id is not null
on conflict (question_id, work_id, evidence_role) do nothing;

-- ============================================================================
-- 5. Idempotently add new tables to supabase_realtime publication
-- ============================================================================

do $$
declare
  v_table text;
  v_tables text[] := array[
    'question_lineage',
    'question_evidence'
  ];
begin
  if exists (
    select 1
    from pg_catalog.pg_publication
    where pubname = 'supabase_realtime'
  ) then
    foreach v_table in array v_tables loop
      if exists (
        select 1
        from information_schema.tables
        where table_schema = 'public'
          and table_name = v_table
      ) and not exists (
        select 1
        from pg_catalog.pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = v_table
      ) then
        execute format(
          'alter publication supabase_realtime add table public.%I',
          v_table
        );
      end if;
    end loop;
  end if;
end;
$$;

-- ============================================================================
-- 6. Replace default area question seeding with 4 canonical decomposition keys
-- ============================================================================

create or replace function public.seed_default_area_questions()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  insert into public.area_extraction_questions (
    area_id,
    key,
    label,
    question_text,
    is_default,
    display_order
  )
  values
    (new.id, 'scientific_questions', 'Questions addressed', 'What scientific questions are addressed?', true, 1),
    (new.id, 'main_findings', 'Main findings', 'What are the main findings?', true, 2),
    (new.id, 'methods_used', 'Methods', 'What methods are used?', true, 3),
    (new.id, 'data_used', 'Data', 'What data are used?', true, 4)
  on conflict (area_id, key) do nothing;

  insert into public.area_synthesis_questions (
    area_id,
    key,
    question_text,
    is_default,
    display_order
  )
  values
    (new.id, 'area_regimes_core', 'Core Paradigm, Physical/Conceptual Regimes & Defining Invariants (T1 Foundation)', true, 1),
    (new.id, 'mechanisms_consensus_arc', 'Established Mechanisms, Cross-Paper Consensus & Scientific Trajectory', true, 2),
    (new.id, 'structural_bottlenecks_contradictions', 'Structural Bottlenecks, Failure Modes & Unresolved Empirical/Theoretical Contradictions', true, 3),
    (new.id, 'capability_envelope_whitespace', 'Method & Data Capability Envelope: T1 Baselines vs. T2 Bridging Intrusions & Unexplored Whitespace', true, 4)
  on conflict (area_id, key) do nothing;

  return new;
end;
$$;

-- Backfill the 4 canonical decomposition keys for all existing scientific areas
insert into public.area_synthesis_questions (
  area_id,
  key,
  question_text,
  is_default,
  display_order
)
select
  sa.id,
  d.key,
  d.question_text,
  true,
  d.display_order
from public.scientific_areas sa
cross join (
  values
    ('area_regimes_core', 'Core Paradigm, Physical/Conceptual Regimes & Defining Invariants (T1 Foundation)', 1),
    ('mechanisms_consensus_arc', 'Established Mechanisms, Cross-Paper Consensus & Scientific Trajectory', 2),
    ('structural_bottlenecks_contradictions', 'Structural Bottlenecks, Failure Modes & Unresolved Empirical/Theoretical Contradictions', 3),
    ('capability_envelope_whitespace', 'Method & Data Capability Envelope: T1 Baselines vs. T2 Bridging Intrusions & Unexplored Whitespace', 4)
) as d(key, question_text, display_order)
on conflict (area_id, key) do nothing;

-- Deactivate (never delete) legacy default synthesis rows
update public.area_synthesis_questions
set is_active = false
where key in ('recent_major_findings', 'high_impact_open_questions')
  and is_default = true
  and is_active = true;
