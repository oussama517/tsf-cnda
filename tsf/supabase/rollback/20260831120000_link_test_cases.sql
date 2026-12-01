-- =============================================================================
-- Rollback de 20260831120000_link_test_cases.
-- Les rattachements déjà posés survivent : seule la porte d'écriture disparaît.
-- =============================================================================

drop function if exists public.unlink_cnda_test_case(text);
drop function if exists public.link_cnda_test_case(text, uuid, text);
