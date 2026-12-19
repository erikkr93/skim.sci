-- Features A, B, C1, C2: Two-tier priorities, per-paper extraction Q&A,
-- area-wide synthesis Q&A, and interactive area chat.

-- ============================================================================
-- Feature A: Two-tier priority on area_candidates (1 = Seed/P1, 2 = Standard/P2)
-- ============================================================================

alter table public.area_candidates
  add column if not exists priority smallint not null default 2
    check (priority in (1, 2));

update public.area_candidates
set priority = 1
where is_seed = true
  and priority <> 1;

create or replace function public.sync_candidate_priority()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.is_seed = true then
      new.priority := 1;
    elsif new.priority = 1 then
      new.is_seed := true;
    end if;
  elsif tg_op = 'UPDATE' then
    if new.priority is distinct from old.priority then
      new.is_seed := (new.priority = 1);
    elsif new.is_seed is distinct from old.is_seed then
      new.priority := case when new.is_seed then 1 else 2 end;
    end if;
  end if;
  return new;
end;
$$;

create trigger sync_area_candidates_priority
  before insert or update on public.area_candidates
  for each row execute function public.sync_candidate_priority();

create index if not exists idx_area_candidates_area_priority
  on public.area_candidates (area_id, priority, decision);

-- ============================================================================
-- Feature B: Per-paper extraction questions & answers
-- ============================================================================

create table public.area_extraction_questions (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  key text not null,
  label text not null,
  question_text text not null,
  is_default boolean not null default false,
  display_order integer not null default 10,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (area_id, key)
);

create table public.paper_question_answers (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  work_id uuid not null references public.works(id) on delete cascade,
  question_id uuid not null references public.area_extraction_questions(id) on delete cascade,
  answer_text text not null,
  confidence text not null default 'medium'
    check (confidence in ('high', 'medium', 'not_stated')),
  evidence_quote text,
  updated_at timestamptz not null default now(),
  unique (area_id, work_id, question_id)
);

-- ============================================================================
-- Feature C1: Area-wide synthesis questions & answers
-- ============================================================================

create table public.area_synthesis_questions (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  key text not null,
  question_text text not null,
  is_default boolean not null default false,
  display_order integer not null default 10,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (area_id, key)
);

create table public.area_synthesis_answers (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  question_id uuid not null references public.area_synthesis_questions(id) on delete cascade,
  answer_markdown text not null,
  cited_work_ids uuid[] not null default '{}',
  seed_count integer not null default 0,
  priority2_count integer not null default 0,
  model_used text,
  generated_at timestamptz not null default now()
);

-- ============================================================================
-- Feature C2: Interactive Area Chat sessions & messages
-- ============================================================================

create table public.area_chat_sessions (
  id uuid primary key default gen_random_uuid(),
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  scope text not null default 'all_included'
    check (scope in ('seeds_only', 'all_included')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.area_chat_messages (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.area_chat_sessions(id) on delete cascade,
  area_id uuid not null references public.scientific_areas(id) on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null,
  cited_work_ids uuid[] not null default '{}',
  model_used text,
  created_at timestamptz not null default now()
);

-- ============================================================================
-- updated_at triggers
-- ============================================================================

create trigger set_area_extraction_questions_updated_at
  before update on public.area_extraction_questions
  for each row execute function public.set_updated_at();

create trigger set_paper_question_answers_updated_at
  before update on public.paper_question_answers
  for each row execute function public.set_updated_at();

create trigger set_area_synthesis_questions_updated_at
  before update on public.area_synthesis_questions
  for each row execute function public.set_updated_at();

create trigger set_area_chat_sessions_updated_at
  before update on public.area_chat_sessions
  for each row execute function public.set_updated_at();

-- ============================================================================
-- Covering & query-pattern indexes
-- ============================================================================

create index idx_area_extraction_questions_area_order
  on public.area_extraction_questions (area_id, display_order);

create index idx_paper_question_answers_area_work
  on public.paper_question_answers (area_id, work_id);

create index idx_paper_question_answers_work_id
  on public.paper_question_answers (work_id);

create index idx_paper_question_answers_question_id
  on public.paper_question_answers (question_id);

create index idx_area_synthesis_questions_area_order
  on public.area_synthesis_questions (area_id, display_order);

create index idx_area_synthesis_answers_area_generated
  on public.area_synthesis_answers (area_id, generated_at desc);

create index idx_area_synthesis_answers_question_generated
  on public.area_synthesis_answers (question_id, generated_at desc);

create index idx_area_chat_sessions_area_updated
  on public.area_chat_sessions (area_id, updated_at desc);

create index idx_area_chat_sessions_user_id
  on public.area_chat_sessions (user_id);

create index idx_area_chat_messages_session_created
  on public.area_chat_messages (session_id, created_at asc);

create index idx_area_chat_messages_area_id
  on public.area_chat_messages (area_id);

-- ============================================================================
-- Row Level Security (RLS)
-- ============================================================================

alter table public.area_extraction_questions enable row level security;
alter table public.paper_question_answers enable row level security;
alter table public.area_synthesis_questions enable row level security;
alter table public.area_synthesis_answers enable row level security;
alter table public.area_chat_sessions enable row level security;
alter table public.area_chat_messages enable row level security;

create policy "Users manage extraction questions for their areas"
  on public.area_extraction_questions
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_extraction_questions.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_extraction_questions.area_id
        and sa.user_id = (select auth.uid())
    )
  );

create policy "Users manage paper question answers for their areas"
  on public.paper_question_answers
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = paper_question_answers.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = paper_question_answers.area_id
        and sa.user_id = (select auth.uid())
    )
  );

create policy "Users manage synthesis questions for their areas"
  on public.area_synthesis_questions
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_synthesis_questions.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_synthesis_questions.area_id
        and sa.user_id = (select auth.uid())
    )
  );

create policy "Users manage synthesis answers for their areas"
  on public.area_synthesis_answers
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_synthesis_answers.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_synthesis_answers.area_id
        and sa.user_id = (select auth.uid())
    )
  );

create policy "Users manage chat sessions for their areas"
  on public.area_chat_sessions
  for all
  to authenticated
  using (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_chat_sessions.area_id
        and sa.user_id = (select auth.uid())
    )
  )
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_chat_sessions.area_id
        and sa.user_id = (select auth.uid())
    )
  );

create policy "Users manage chat messages for their areas"
  on public.area_chat_messages
  for all
  to authenticated
  using (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_chat_messages.area_id
        and sa.user_id = (select auth.uid())
    )
    and exists (
      select 1 from public.area_chat_sessions s
      where s.id = area_chat_messages.session_id
        and s.area_id = area_chat_messages.area_id
        and s.user_id = (select auth.uid())
    )
  )
  with check (
    exists (
      select 1 from public.scientific_areas sa
      where sa.id = area_chat_messages.area_id
        and sa.user_id = (select auth.uid())
    )
    and exists (
      select 1 from public.area_chat_sessions s
      where s.id = area_chat_messages.session_id
        and s.area_id = area_chat_messages.area_id
        and s.user_id = (select auth.uid())
    )
  );

-- ============================================================================
-- Explicit least-privilege table grants (zero grants to anon)
-- ============================================================================

revoke all privileges on table
  public.area_extraction_questions,
  public.paper_question_answers,
  public.area_synthesis_questions,
  public.area_synthesis_answers,
  public.area_chat_sessions,
  public.area_chat_messages
from anon;

grant select, insert, update, delete on table
  public.area_extraction_questions,
  public.paper_question_answers,
  public.area_synthesis_questions,
  public.area_synthesis_answers,
  public.area_chat_sessions,
  public.area_chat_messages
to authenticated;

grant all privileges on table
  public.area_extraction_questions,
  public.paper_question_answers,
  public.area_synthesis_questions,
  public.area_synthesis_answers,
  public.area_chat_sessions,
  public.area_chat_messages
to service_role;

-- ============================================================================
-- Default extraction & synthesis question seeding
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
    (new.id, 'recent_major_findings', 'What are the recent major findings in this area?', true, 1),
    (new.id, 'high_impact_open_questions', 'What are the open questions with high impact?', true, 2)
  on conflict (area_id, key) do nothing;

  return new;
end;
$$;

create trigger seed_default_area_questions_after_insert
  after insert on public.scientific_areas
  for each row execute function public.seed_default_area_questions();

-- Backfill defaults for all existing scientific areas
insert into public.area_extraction_questions (
  area_id,
  key,
  label,
  question_text,
  is_default,
  display_order
)
select
  sa.id,
  d.key,
  d.label,
  d.question_text,
  true,
  d.display_order
from public.scientific_areas sa
cross join (
  values
    ('scientific_questions', 'Questions addressed', 'What scientific questions are addressed?', 1),
    ('main_findings', 'Main findings', 'What are the main findings?', 2),
    ('methods_used', 'Methods', 'What methods are used?', 3),
    ('data_used', 'Data', 'What data are used?', 4)
) as d(key, label, question_text, display_order)
on conflict (area_id, key) do nothing;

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
    ('recent_major_findings', 'What are the recent major findings in this area?', 1),
    ('high_impact_open_questions', 'What are the open questions with high impact?', 2)
) as d(key, question_text, display_order)
on conflict (area_id, key) do nothing;
