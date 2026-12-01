-- =============================================================================
-- Rollback de 20260831100000_teletransmission_model.
--
-- La valeur « inconnu » de `return_file_kind` n'est PAS retirée : PostgreSQL ne
-- sait pas supprimer une valeur d'énumération, et les retours déjà rangés là
-- perdraient leur classement. Elle reste, inutilisée.
-- =============================================================================

drop view if exists public.teletransmissions;
drop function if exists app.batch_teletransmission_status(uuid);
drop function if exists public.classify_return_file(text, text);

alter table public.return_files
  drop constraint if exists return_files_invoice_fk;

alter table public.return_files
  drop column if exists invoice_id,
  drop column if exists parse_error_message,
  drop column if exists parse_error_code,
  drop column if exists parsed;
