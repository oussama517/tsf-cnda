-- Rollback 20261201100000 : remettre les valeurs d'origine de la bibliothèque.
update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,2,is_solo_long_distance}', 'true'::jsonb)
 where case_code = '15' and scenario #>> '{transports,2,date}' = '2025-07-14';

update public.cnda_case_library
   set scenario = jsonb_set(jsonb_set(scenario,
         '{transports,2,empty_leg_hospitalisation}', 'false'::jsonb),
         '{transports,3,empty_leg_hospitalisation}', 'true'::jsonb)
 where case_code = '16' and scenario #>> '{transports,3,date}' = '2025-07-15';

update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,1,empty_leg_hospitalisation}', 'true'::jsonb)
 where case_code = '19' and scenario #>> '{transports,1,date}' = '2025-07-14';
