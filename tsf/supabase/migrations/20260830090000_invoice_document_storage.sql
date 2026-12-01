-- =============================================================================
-- 20260830090000_invoice_document_storage
-- Le bucket privé qui reçoit les factures 606b aplaties.
-- Rollback : supabase/rollback/20260830090000_invoice_document_storage.sql
--
-- `register_invoice_document()` calcule déjà le chemin, préfixé par
-- l'identifiant de société :
--
--   <company_id>/invoices/<numero>/<kind>-<NN>.pdf
--
-- Ce préfixe n'isole rien par lui-même : sans policy, tout compte authentifié
-- lirait le dossier d'une autre société en devinant son identifiant. Les
-- policies ci-dessous font du premier segment du chemin la frontière, exactement
-- comme `app.current_company_id()` la fait pour les tables.
--
-- Le bucket est PRIVÉ. Une facture porte le NIR, l'identité du bénéficiaire et
-- son état de santé implicite : une URL publique, même longue, serait
-- indexable et définitive.
-- =============================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('invoice-documents', 'invoice-documents', false, 10485760, array['application/pdf'])
on conflict (id) do update
  set public             = false,
      file_size_limit    = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- ---------------------------------------------------------------------------
-- Le premier segment du chemin EST la société.
-- ---------------------------------------------------------------------------
create or replace function app.storage_company_id(p_name text)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case
    when split_part(coalesce(p_name, ''), '/', 1) ~
         '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then split_part(p_name, '/', 1)::uuid
  end
$$;

comment on function app.storage_company_id(text) is
  'Société propriétaire d''un objet de stockage, lue au premier segment de son chemin.';

drop policy if exists invoice_documents_read_own on storage.objects;
create policy invoice_documents_read_own on storage.objects
  for select to authenticated
  using (
    bucket_id = 'invoice-documents'
    and app.storage_company_id(name) = app.current_company_id()
  );

-- L'écriture reste possible pour que l'application dépose le rendu, mais
-- seulement dans le dossier de SA société.
drop policy if exists invoice_documents_write_own on storage.objects;
create policy invoice_documents_write_own on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'invoice-documents'
    and app.storage_company_id(name) = app.current_company_id()
  );

-- Un document déjà déposé peut être RÉÉCRIT par sa société — la régénération
-- d'un même instantané doit rester possible — mais jamais par une autre.
drop policy if exists invoice_documents_update_own on storage.objects;
create policy invoice_documents_update_own on storage.objects
  for update to authenticated
  using (
    bucket_id = 'invoice-documents'
    and app.storage_company_id(name) = app.current_company_id()
  )
  with check (
    bucket_id = 'invoice-documents'
    and app.storage_company_id(name) = app.current_company_id()
  );

-- Aucune policy de suppression : une facture transmise ne se retire pas du
-- stockage depuis l'application. Le retrait relève de l'administration, avec
-- la clé de service et une trace.
