-- Rollback 20261211100000 : retour aux valeurs de la migration 20261201100000 (lecture Annexe 30 Loire).
update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,2,is_solo_long_distance}', 'false'::jsonb)
 where case_code = '15' and scenario #>> '{transports,2,date}' = '2025-07-14';
update public.cnda_case_library
   set scenario = jsonb_set(jsonb_set(scenario,
         '{transports,2,empty_leg_hospitalisation}', 'true'::jsonb),
         '{transports,3,empty_leg_hospitalisation}', 'false'::jsonb)
 where case_code = '16' and scenario #>> '{transports,3,date}' = '2025-07-15';
update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{transports,1,empty_leg_hospitalisation}', 'false'::jsonb)
 where case_code = '19' and scenario #>> '{transports,1,date}' = '2025-07-14';
