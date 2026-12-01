-- Rollback 20261116100000 : retour au schéma C2S « cas 19 » de 20261115120000.
update public.cnda_case_library set scenario = jsonb_set(scenario,'{coverage_rate}','0'::jsonb) where case_code in ('15','15 Bis','21','22');
-- puis ré-appliquer b2_flow de migrations/20261115120000_taux_055_et_schema_c2s_annexe30.sql (CREATE OR REPLACE).
