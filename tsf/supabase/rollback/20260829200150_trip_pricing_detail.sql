-- Rollback de 20260829200150_trip_pricing_detail.
-- Rend au moteur tarifaire sa signature d'origine, sans les kilomètres
-- facturés ni le montant des abattements.
--
-- À appliquer APRÈS le rollback de 20260829200200 : le sérialiseur v2 lit ces
-- deux colonnes, et le type 4T perdrait son montant d'abattements.
--
-- Le corps d'origine est celui de 20260829180100_pricing_engine.sql : le
-- rejouer suffit à restaurer la fonction, la migration se terminant par un
-- `create or replace`.

drop function if exists app.trip_pricing(uuid, public.invoice_forfait_kind);
\echo 'Rejouer supabase/migrations/20260829180100_pricing_engine.sql pour'
\echo 'restaurer app.trip_pricing dans sa forme à neuf colonnes.'
