-- Rollback de 20260829180100_pricing_engine.
-- Retire le moteur tarifaire. Les lignes déjà calculées restent en base ; plus
-- rien ne sait en produire ni vérifier qu'elles suivent le barème.

drop function if exists public.apply_invoice_pricing(uuid);
drop function if exists public.compute_invoice_pricing(uuid);
drop function if exists app.trip_pricing(uuid, public.invoice_forfait_kind);
drop function if exists app.trip_time_context(timestamptz, timestamptz, text, text);
drop function if exists app.is_french_holiday(date, text);
drop function if exists app.easter_sunday(integer);
