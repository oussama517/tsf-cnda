-- =============================================================================
-- Rollback de 20260903210000_pecplus_module.
--
-- Retire tout PEC+ : le schéma `pecplus`, les huit tables `pecplus_*`, les trois
-- types et les fonctions publiques du module.
--
-- Rien à restaurer : la migration annulée n'avait modifié aucune table ni
-- fonction existante, ni du B2 ni de SEFi. `facturation_engine()` n'avait pas
-- été touchée non plus.
--
-- Les données perdues sont le journal des appels PEC+. Tant que le drapeau n'a
-- jamais été levé, il est vide par construction.
-- =============================================================================

drop function if exists public.pecplus_readiness(uuid);
drop function if exists public.pecplus_proposition(uuid);
drop function if exists public.pecplus_purger_traces(uuid);
drop function if exists public.pecplus_nom_fichier_traces(uuid, integer, date);
drop function if exists public.pecplus_traces(uuid, date, date);
drop function if exists public.pecplus_journaliser_reponse(
  uuid, text, public.pecplus_call_status, text, text, text, text, date, text,
  text, text, text, text, text, numeric, boolean, boolean, text, text);
drop function if exists public.pecplus_journaliser_appel(
  uuid, text, text, date, date, text, boolean, boolean, boolean, boolean,
  date, text, uuid, uuid);
drop function if exists public.pecplus_controler_entree(
  date, date, text, date, boolean, date, text);

drop trigger if exists pecplus_requests_immutable on public.pecplus_requests;
drop function if exists pecplus.requests_append_only();
drop function if exists pecplus.exiger_actif(uuid);
drop function if exists pecplus.actif(uuid);

drop table if exists public.pecplus_b2_mapping;
drop table if exists public.pecplus_requests;
drop table if exists public.pecplus_errors;
drop table if exists public.pecplus_reglement_destinations;
drop table if exists public.pecplus_situations;
drop table if exists public.pecplus_natures_assurance;
drop table if exists public.pecplus_prestation_codes;
drop table if exists public.pecplus_settings;
drop table if exists public.pecplus_endpoints;

drop type if exists public.pecplus_call_status;
drop type if exists public.pecplus_call_mode;
drop type if exists public.pecplus_offer;

drop schema if exists pecplus cascade;
