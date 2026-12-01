-- Rollback de 20260828120200_business_schema.
-- DESTRUCTIF : supprime toutes les données métier.

drop trigger if exists batches_sync_link_status on public.transmission_batches;
drop function if exists app.sync_batch_invoice_status();

drop table if exists public.noemie_returns;
drop table if exists public.transmission_batch_invoices;
drop table if exists public.transmission_batches;
drop table if exists public.invoices;
drop table if exists public.prescriptions;
drop table if exists public.transport_jobs;
drop table if exists public.shared_transport_groups;
drop table if exists public.patients;
