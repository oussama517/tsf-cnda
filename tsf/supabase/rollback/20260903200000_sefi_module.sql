-- =============================================================================
-- Rollback de 20260903200000_sefi_module.
--
-- Retire tout le socle SEFi : le schéma `sefi`, les huit tables `sefi_*`, les
-- cinq types, et les fonctions publiques du module.
--
-- Ce rollback ne touche RIEN du B2, pour la raison simple que la migration
-- qu'il annule n'y avait rien touché non plus : aucune colonne n'a été ajoutée
-- à une table existante, aucune fonction du moteur B2 n'a été remplacée. Il n'y
-- a donc rien à restaurer, seulement à supprimer.
--
-- Les données perdues sont celles du journal SEFi. Tant que le drapeau n'a
-- jamais été activé, il est vide par construction.
-- =============================================================================

drop function if exists public.sefi_readiness(uuid);
drop function if exists public.sefi_pj_retards(uuid);
drop function if exists public.sefi_purger_echanges(uuid);
drop function if exists public.sefi_conservation(uuid);
drop function if exists public.sefi_journaliser_reponse(
  uuid, text, public.sefi_technical_status, public.sefi_functional_status,
  text, text, public.sefi_error_severity);
drop function if exists public.sefi_journaliser_appel(uuid, text, text, text, uuid, smallint);
drop function if exists public.facturation_engine(uuid);

drop trigger if exists sefi_exchanges_immutable on public.sefi_exchanges;
drop function if exists sefi.exchanges_append_only();
drop function if exists sefi.exiger_actif(uuid);
drop function if exists sefi.actif(uuid);

drop table if exists public.sefi_pj_documents;
drop table if exists public.sefi_pj_lots;
drop table if exists public.sefi_pj_natures;
drop table if exists public.sefi_exchanges;
drop table if exists public.sefi_lot_ranges;
drop table if exists public.sefi_settings;
drop table if exists public.sefi_operations;
drop table if exists public.sefi_endpoints;

drop type if exists public.sefi_pj_document_status;
drop type if exists public.sefi_pj_lot_status;
drop type if exists public.sefi_error_severity;
drop type if exists public.sefi_functional_status;
drop type if exists public.sefi_technical_status;

drop schema if exists sefi cascade;
