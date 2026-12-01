-- Rollback 20261130100000 : ré-appliquer les définitions précédentes de app.trip_pricing
-- (20261125100000_correctifs_cr_preexamen_cnda.sql) et de public.b2_tracer_acts
-- (20260829180200_b2_tracer_acts.sql), puis supprimer la fonction ajoutée.
-- L'ordre compte : trip_pricing référence app.km_unit_price_cents.
--   1. rejouer la fonction app.trip_pricing de 20261125100000 ;
--   2. rejouer la fonction public.b2_tracer_acts de 20260829180200 ;
--   3. exécuter la ligne ci-dessous.
drop function if exists app.km_unit_price_cents(numeric, numeric, numeric);
