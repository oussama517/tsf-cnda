-- Rollback de 20260830090000_invoice_document_storage.
-- ATTENTION : supprime les policies qui isolent les documents par société. Le
-- bucket lui-même est CONSERVÉ : le détruire emporterait des factures
-- réglementaires, que la conformité impose de garder.

drop policy if exists invoice_documents_read_own   on storage.objects;
drop policy if exists invoice_documents_write_own  on storage.objects;
drop policy if exists invoice_documents_update_own on storage.objects;
drop function if exists app.storage_company_id(text);

\echo 'Bucket invoice-documents conservé. Le supprimer emporterait des'
\echo 'factures réglementaires : le faire explicitement si nécessaire.'
