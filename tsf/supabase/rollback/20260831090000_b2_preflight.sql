-- =============================================================================
-- Rollback de 20260831090000_b2_preflight.
-- Le fichier repart sans contrôle local : ses défauts de structure ne se
-- découvrent alors qu'au message de service, deux jours plus tard.
-- =============================================================================

drop function if exists public.b2_file_preflight(uuid);
drop function if exists app.b2_get(text, text, text);
