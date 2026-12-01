-- =============================================================================
-- Rollback de 20260831090100_transmission_journal.
--
-- Le journal des tentatives est perdu : il n'existe nulle part ailleurs. Les
-- exporter avant si le dossier de conformité en dépend.
-- =============================================================================

drop function if exists public.cnda_test_plan();
drop table if exists public.cnda_test_executions;
drop function if exists public.cnda_test_cases();

drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text);

drop trigger if exists transmissions_immutable on public.transmissions;
drop function if exists app.forbid_transmission_mutation();
drop table if exists public.transmissions;
drop type if exists public.transmission_attempt_status;
drop type if exists public.transmission_transport;
