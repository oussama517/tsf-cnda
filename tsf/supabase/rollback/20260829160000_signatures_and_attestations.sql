-- Rollback de 20260829160000_signatures_and_attestations.
-- ATTENTION : DÉTRUIT DES DONNÉES. Supprime les attestations de fin de
-- transport et les actifs de signature, et ramène la facture à un seul bloc
-- « Fait à / Le », ce qui rend le formulaire 606b non conforme.
-- À appliquer après le rollback de 20260829160100.

drop trigger if exists transport_attestations_guard_frozen on public.transport_attestations;
drop trigger if exists transport_attestations_touch_updated_at on public.transport_attestations;
drop table if exists public.transport_attestations cascade;
drop function if exists app.guard_frozen_attestation();

alter table public.invoices
  drop constraint if exists invoices_company_signature_dated,
  drop constraint if exists invoices_insured_signature_exclusive,
  drop constraint if exists invoices_insured_signature_fk,
  drop constraint if exists invoices_company_signature_fk;

alter table public.invoices
  drop column if exists insured_signature_asset_id,
  drop column if exists attestation_on,
  drop column if exists attestation_city,
  drop column if exists company_signed_at,
  drop column if exists company_signature_asset_id,
  drop column if exists invoice_copy;

drop trigger if exists signature_assets_immutable on public.signature_assets;
drop table if exists public.signature_assets cascade;
drop function if exists app.forbid_signature_mutation();

drop type if exists public.signature_asset_kind;
drop type if exists public.invoice_copy_kind;
