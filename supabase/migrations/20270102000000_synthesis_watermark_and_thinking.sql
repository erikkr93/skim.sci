-- Additive Phase 1 migration: area synthesis readiness watermark and per-user thinking_levels.

alter table public.scientific_areas
  add column if not exists last_synthesized_at timestamptz;

update public.scientific_areas sa
set last_synthesized_at = sub.max_gen
from (
  select area_id, max(generated_at) as max_gen
  from public.area_synthesis_answers
  group by area_id
) sub
where sa.id = sub.area_id
  and sa.last_synthesized_at is null;

alter table public.user_llm_settings
  add column if not exists thinking_levels jsonb not null default '{}'::jsonb;
