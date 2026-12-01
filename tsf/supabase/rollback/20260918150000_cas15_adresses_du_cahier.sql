-- Rollback de 20260918150000_cas15_adresses_du_cahier : remet les adresses
-- interverties d'avant. Les brouillons déjà préremplis ne changent pas.

update public.cnda_case_library l
   set scenario = jsonb_set(l.scenario, '{transports}', (
         select jsonb_agg(
                  t || jsonb_build_object(
                    'origin_address', case t ->> 'origin_insee'
                                        when '38053' then '179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu'
                                        else 'CH de Valence, Rue de la Gare, 26000 Valence' end,
                    'destination_address', case t ->> 'destination_insee'
                                        when '38053' then '179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu'
                                        else 'CH de Valence, Rue de la Gare, 26000 Valence' end)
                  order by n)
         from jsonb_array_elements(l.scenario -> 'transports') with ordinality as a(t, n)))
 where l.case_code = '15';
