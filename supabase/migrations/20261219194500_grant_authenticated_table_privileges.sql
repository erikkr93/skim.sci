-- Explicit least-privilege table grants for Supabase Data API (RLS enforces row ownership).
grant usage on schema public to authenticated, service_role;

grant select, insert, update, delete on table
  public.scientific_areas,
  public.area_scan_runs,
  public.area_candidates,
  public.paper_analyses,
  public.paper_relations,
  public.scientific_questions,
  public.question_events
to authenticated;

-- works stays SELECT-only for authenticated users (mutations go through service_role or guarded RPCs).
grant select on table public.works to authenticated;

-- Ensure backend service_role retains full access.
grant all privileges on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to authenticated, service_role;
