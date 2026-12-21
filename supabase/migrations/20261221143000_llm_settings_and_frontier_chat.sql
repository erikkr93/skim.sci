-- Per-user LLM model & prompt overrides + frontier chat session kind.

create table if not exists public.user_llm_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  models jsonb not null default '{}'::jsonb,
  prompts jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

drop trigger if exists set_user_llm_settings_updated_at on public.user_llm_settings;
create trigger set_user_llm_settings_updated_at
  before update on public.user_llm_settings
  for each row execute function public.set_updated_at();

alter table public.user_llm_settings enable row level security;

drop policy if exists "Users manage their own llm settings" on public.user_llm_settings;
create policy "Users manage their own llm settings"
  on public.user_llm_settings
  for all
  to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

revoke all privileges on table public.user_llm_settings from anon;
grant select, insert, update, delete on table public.user_llm_settings to authenticated;
grant all privileges on table public.user_llm_settings to service_role;

alter table public.area_chat_sessions
  add column if not exists chat_kind text not null default 'insights'
    check (chat_kind in ('insights', 'frontier'));

create index if not exists idx_area_chat_sessions_area_kind_updated
  on public.area_chat_sessions (area_id, chat_kind, updated_at desc);
