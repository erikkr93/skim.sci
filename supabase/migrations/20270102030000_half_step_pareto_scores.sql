-- Additive migration: upgrade scientific_questions impact_score and feasibility_score
-- from integer (smallint) to half-step (0.5) double precision in [1.0, 5.0].
-- Non-destructive: existing integer values 1..5 remain valid as 1.0..5.0.

alter table public.scientific_questions
  drop constraint if exists scientific_questions_impact_score_check,
  drop constraint if exists scientific_questions_feasibility_score_check;

alter table public.scientific_questions
  alter column impact_score type double precision
    using impact_score::double precision,
  alter column feasibility_score type double precision
    using feasibility_score::double precision;

alter table public.scientific_questions
  add constraint scientific_questions_impact_score_check
    check (
      impact_score is null
      or (
        impact_score >= 1.0
        and impact_score <= 5.0
        and (impact_score * 2.0) = floor(impact_score * 2.0)
      )
    ),
  add constraint scientific_questions_feasibility_score_check
    check (
      feasibility_score is null
      or (
        feasibility_score >= 1.0
        and feasibility_score <= 5.0
        and (feasibility_score * 2.0) = floor(feasibility_score * 2.0)
      )
    );
