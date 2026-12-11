-- =============================================================================
-- 20261211100000_bibliotheque_cas_15_16_19_cahier_v03
-- Annule la migration 20261201100000 : retour aux indicateurs par trajet du Cahier de test
-- « Facturation B2 NC TAXIS v03.00.00 » du CNDA (cas 15, 16, 19), qui fait foi pour ces cas.
-- Le CR du 11/12/2026 a refusé les flux produits avec la lecture de la feuille Loire
-- « LISTE DES CAS ANNEXE 30 » (AB4 pour le cas 15, RX1 pour le cas 19, KXN des trois cas).
-- Rollback : supabase/rollback/20261211100000_bibliotheque_cas_15_16_19_cahier_v03.sql
--
--  Cas 15, trajet 3 (4 malades) : retour à vide = O ET trajet seul > 33 km = O  -> AB0 + RX1.
--  Cas 16, trajets 4 (4 malades) et 5 (1 malade) : retour à vide = O (trajet seul O sur 1 et 4).
--  Cas 19, trajets 1 et 2 : retour à vide = O sur les deux (RX1 quantité 02), refus partagé O sur les deux.
-- Idempotente : chaque mise à jour est gardée par la valeur actuelle.
-- =============================================================================
update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,2,is_solo_long_distance}', 'true'::jsonb)
 where case_code = '15'
   and scenario #>> '{transports,2,date}' = '2025-07-14'
   and (scenario #>> '{transports,2,is_solo_long_distance}')::boolean is not true;

update public.cnda_case_library
   set scenario = jsonb_set(jsonb_set(scenario,
         '{transports,2,empty_leg_hospitalisation}', 'false'::jsonb),
         '{transports,3,empty_leg_hospitalisation}', 'true'::jsonb)
 where case_code = '16'
   and scenario #>> '{transports,3,date}' = '2025-07-15'
   and (scenario #>> '{transports,3,empty_leg_hospitalisation}')::boolean is not true;

update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,1,empty_leg_hospitalisation}', 'true'::jsonb)
 where case_code = '19'
   and scenario #>> '{transports,1,date}' = '2025-07-14'
   and (scenario #>> '{transports,1,empty_leg_hospitalisation}')::boolean is not true;
