-- Rollback de 20260829180400_b2_serializer.
-- ATTENTION : DÉTRUIT les fichiers B2 déjà produits, y compris leur empreinte,
-- donc la preuve de ce qui a été transmis.
--
-- set_transmission_batch_status() est ensuite restaurée en rejouant
-- 20260829140000_cnda_conformity.sql.

drop function if exists public.build_b2_file(uuid);
drop function if exists public.b2_flow(uuid);
drop trigger if exists transmission_files_immutable on public.transmission_files;
drop table if exists public.transmission_files cascade;
drop function if exists app.forbid_transmission_file_mutation();
