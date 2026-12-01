-- =============================================================================
-- Rollback de 20260831160000_noemie_parser_architecture.
-- Les retours restent conservés bruts ; seule l'architecture d'analyse s'en va.
-- =============================================================================

drop function if exists public.parse_return_file(uuid);
drop function if exists public.return_parsing_readiness();
drop table if exists public.noemie_field_layout;
drop table if exists public.return_parsers;
drop function if exists public.return_category(public.return_file_kind, text);
