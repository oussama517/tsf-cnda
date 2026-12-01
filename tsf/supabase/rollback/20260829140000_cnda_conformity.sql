-- Rollback de 20260829140000_cnda_conformity.
-- ATTENTION : lève l'immuabilité des barèmes historisés, exigée par le § 2.7 du
-- cahier de test CNDA. Le logiciel cesse alors d'être conforme sur ce point.
-- Les colonnes ajoutées sont supprimées, avec les données qu'elles portent.

drop trigger if exists company_tariffs_guard_historised on public.company_tariffs;
drop function if exists app.guard_historised_tariff();

alter table public.noemie_returns  drop column if exists reference;
alter table public.invoices        drop column if exists local_supplement_detail;
alter table public.transport_jobs  drop column if exists local_supplement_code;

alter table public.invoices
  drop constraint if exists invoices_shared_refusal_excludes_advance_waiver;

alter table public.vehicles
  drop column if exists ads_local_organisme,
  drop column if exists ads_department,
  drop column if exists ads_insee;

alter table public.patients
  drop column if exists birth_rank,
  drop column if exists postal_code,
  drop column if exists address;

alter table public.companies
  drop column if exists b2_test_mode,
  drop column if exists b2_agreement_number;

-- set_transmission_batch_status(), b2_invoice_readiness() et
-- b2_invoice_payload() sont restaurées par le rejeu de
-- 20260828120400 et 20260829090400.
