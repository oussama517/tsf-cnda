-- =============================================================================
-- 20260918150000_cas15_adresses_du_cahier
-- Cas 15 de la bibliothèque : les adresses du cahier, dans le bon sens.
-- Rollback : supabase/rollback/20260918150000_cas15_adresses_du_cahier.sql
--
-- Cahier de tests v03.00.00, pages 24 et 25 : le trajet n° 1 part de « Rue de
-- la Gare, 38300 Bourgoin-Jallieu » pour « CH de Valence, 179 Bd Maréchal
-- Juin, 26000 Valence » ; le n° 2 fait le chemin inverse ; le n° 3 refait le
-- premier. La bibliothèque avait interverti les deux rues : « 179 Bd Maréchal
-- Juin » à Bourgoin, « Rue de la Gare » à Valence.
--
-- Les adresses n'entrent pas dans le flux B2 — seuls les codes INSEE y vont,
-- et ils étaient justes —, mais le 606b du cas 15 les imprime.
--
-- Seules les deux adresses de chaque trajet changent. La mise à jour ne
-- porte que sur la ligne du cas 15 telle qu'elle était : relancée, elle ne
-- fait rien.
-- =============================================================================

update public.cnda_case_library l
   set scenario = jsonb_set(l.scenario, '{transports}', (
         select jsonb_agg(
                  t || jsonb_build_object(
                    'origin_address', case t ->> 'origin_insee'
                                        when '38053' then 'Rue de la Gare, 38300 Bourgoin-Jallieu'
                                        else 'CH de Valence, 179 Bd Maréchal Juin, 26000 Valence' end,
                    'destination_address', case t ->> 'destination_insee'
                                        when '38053' then 'Rue de la Gare, 38300 Bourgoin-Jallieu'
                                        else 'CH de Valence, 179 Bd Maréchal Juin, 26000 Valence' end)
                  order by n)
         from jsonb_array_elements(l.scenario -> 'transports') with ordinality as a(t, n)))
 where l.case_code = '15'
   and l.scenario -> 'transports' -> 0 ->> 'origin_address' = '179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu';
