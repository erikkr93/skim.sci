-- Idempotently enable Supabase Realtime Postgres changes for core pipeline tables.
do $$
declare
  v_table text;
  v_tables text[] := array[
    'scientific_areas',
    'area_scan_runs',
    'area_candidates',
    'paper_analyses',
    'paper_question_answers',
    'paper_relations',
    'area_synthesis_answers',
    'scientific_questions',
    'question_events'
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
