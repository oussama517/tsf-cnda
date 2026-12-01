-- =============================================================================
-- Rollback de 20260831130100_cnda_case_library.
-- Les cas préremplis disparaissent ; les factures déjà saisies depuis eux
-- restent, puisqu'elles sont passées par le parcours normal.
-- =============================================================================

drop function if exists public.cnda_case_catalog();
drop function if exists public.cnda_case_draft(text);
drop table if exists public.cnda_case_library;

alter table public.companies drop column if exists cnda_mode;
drop type if exists public.cnda_mode;
