-- Rollback 20261125100000 : supprimer le déclencheur, remettre les taux, puis ré-appliquer
-- les définitions de app.trip_time_context (20260830150000), app.trip_pricing (20260831140000),
-- public.b2_invoice_readiness (20260830170000) et public.b2_flow (20261116110000).
drop trigger if exists transport_jobs_grande_ville on public.transport_jobs;
drop function if exists app.set_grande_ville_eligible();
drop function if exists app.is_grande_ville_insee(text);
update public.cnda_case_library set scenario = jsonb_set(scenario, '{coverage_rate}', '65'::jsonb) where case_code in ('17','18','19','20');
