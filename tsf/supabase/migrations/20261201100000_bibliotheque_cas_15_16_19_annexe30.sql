-- =============================================================================
-- 20261201100000_bibliotheque_cas_15_16_19_annexe30
-- Bibliothèque de cas : trois écarts avec l'Annexe 30 (le fichier du CNDA qui fait foi).
-- Rollback : supabase/rollback/20261201100000_bibliotheque_cas_15_16_19_annexe30.sql
--
-- SOURCE. Annexe 30, feuille « LISTE DES CAS ANNEXE 30 » (une ligne par trajet) et feuilles de
-- flux « CONVENTION CAS 15 », « CONVENTION CAS 16 », « TP CONTRE TP CAS 3 ».
--
--  1. Cas 15, trajet 3 (4 patients, 14/07) : l'Annexe dit « trajet seul = NON » (abattement de
--     37 %, traceur AB4). La bibliothèque le marquait « trajet seul » (abattement de 5 %, traceur
--     AB0). Vérifié sur le KXN de l'Annexe (122,83 €, cas 15) : 36 km x 1,08 = 38,88 ; 36 km x
--     1,62 x 65 % = 37,91 ; 36 km x 2,03 x 63 % = 46,04.
--  2. Cas 16 : le retour à vide porte sur les trajets 3 (14/07, 17h00) et 5 (15/07, 20h00), pas sur
--     les trajets 4 et 5. Le traceur RX1 reste en quantité 02.
--  3. Cas 19 (« TP CONTRE TP CAS 3 », 2 trajets) : retour à vide sur UN seul trajet (RX1 en
--     quantité 01), le trajet 1 ; la bibliothèque le posait sur les deux. Vérifié sur le KXN de
--     l'Annexe (237,77 €) : un seul trajet à 2,42 x 59 km, l'autre à 1,61 x 59 km.
--
-- Le cas 18 (« TP CONTRE TP CAS 2 », retour à vide OUI) est conforme : non touché.
-- Chaque mise à jour est gardée par la valeur actuelle : rejouée, elle ne change plus rien.
-- =============================================================================

-- 1. Cas 15, trajet 3 : pas de « trajet seul ».
update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,2,is_solo_long_distance}', 'false'::jsonb)
 where case_code = '15'
   and scenario #>> '{transports,2,date}' = '2025-07-14'
   and (scenario #>> '{transports,2,is_solo_long_distance}')::boolean is true;

-- 2. Cas 16 : retour à vide sur les trajets 3 et 5, pas 4 et 5.
update public.cnda_case_library
   set scenario = jsonb_set(jsonb_set(scenario,
         '{transports,2,empty_leg_hospitalisation}', 'true'::jsonb),
         '{transports,3,empty_leg_hospitalisation}', 'false'::jsonb)
 where case_code = '16'
   and scenario #>> '{transports,2,date}' = '2025-07-14'
   and scenario #>> '{transports,3,date}' = '2025-07-15'
   and (scenario #>> '{transports,3,empty_leg_hospitalisation}')::boolean is true;

-- 3. Cas 19 : retour à vide sur le trajet 1 seulement.
update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,1,empty_leg_hospitalisation}', 'false'::jsonb)
 where case_code = '19'
   and scenario #>> '{transports,1,date}' = '2025-07-14'
   and (scenario #>> '{transports,1,empty_leg_hospitalisation}')::boolean is true;
