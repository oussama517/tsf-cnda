-- Rollback de 20260829180200_b2_tracer_acts.
-- Retire les actes traceurs. Une facture émise ensuite ne décrirait plus son
-- contexte à l'organisme : nuit, jour férié, transport partagé, retour à vide
-- et refus du partage disparaîtraient du flux.

drop function if exists public.b2_tracer_acts(uuid);
