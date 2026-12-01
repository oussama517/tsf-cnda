-- Rollback de 20260829180000_tariff_parameters.
-- ATTENTION : DÉTRUIT le référentiel conventionnel. Sans lui, le moteur
-- tarifaire ne peut plus résoudre aucun montant.
-- À appliquer après le rollback de 20260829180100.

drop function if exists public.applicable_tariff(uuid, date);
drop function if exists app.tariff_numeric(text, text, text, date);
drop function if exists app.tariff_cents(text, text, text, date);
drop function if exists app.tariff_parameter(text, text, text, date);
drop trigger if exists tariff_parameters_guard_historised on public.tariff_parameters;
drop trigger if exists tariff_parameters_touch_updated_at on public.tariff_parameters;
drop table if exists public.tariff_parameters cascade;
drop function if exists app.guard_historised_parameter();
drop type if exists public.tariff_scope;
