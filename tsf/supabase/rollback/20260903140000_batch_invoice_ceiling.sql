-- =============================================================================
-- Rollback de 20260903140000_batch_invoice_ceiling.
--
-- Retire le plafond de 999 factures par lot. Sans lui, un lot plus grand se
-- déclare tronqué dans son type 6 et n'est refusé qu'au contrôle du fichier,
-- par un message qui ne nomme pas la cause.
-- =============================================================================

drop trigger if exists transmission_batch_invoices_ceiling
  on public.transmission_batch_invoices;
drop function if exists app.guard_batch_invoice_ceiling();
