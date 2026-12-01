-- =============================================================================
-- Rollback de 20260830180000_returns_and_technical_test.
--
-- Les fichiers retours déjà relevés sont perdus : ils ne vivent que dans cette
-- table. Les exporter avant, si le dossier de conformité en dépend.
-- =============================================================================

drop function if exists public.batches_awaiting_return();
drop function if exists public.acknowledge_return_file(uuid);
drop function if exists public.import_return_file(text, text, public.return_file_kind, text);
drop function if exists public.b2_technical_test_file(uuid);

drop trigger if exists return_files_immutable on public.return_files;
drop function if exists app.forbid_return_file_mutation();

drop table if exists public.return_files;
drop type if exists public.return_file_kind;
