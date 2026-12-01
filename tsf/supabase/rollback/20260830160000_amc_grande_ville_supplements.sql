-- =============================================================================
-- Rollback de 20260830160000_amc_grande_ville_supplements.
--
-- Restitue le recoupement BINAIRE des parts. Les lignes portant une part
-- complémentaire non nulle le violeraient : elles sont ramenées sur la part
-- assuré, seule destination possible dans le schéma antérieur.
-- =============================================================================

update public.invoice_lines
   set insured_cents = insured_cents + amc_cents,
       amc_cents     = 0
 where amc_cents > 0;

alter table public.invoice_lines
  drop constraint if exists invoice_lines_parts_balance;

alter table public.invoice_lines
  add constraint invoice_lines_parts_balance
  check (base_cents = organisme_cents + insured_cents);

alter table public.invoice_lines
  drop column if exists amc_cents;

drop trigger if exists transport_jobs_sync_local_supplements on public.transport_jobs;
drop function if exists app.sync_local_supplements();

alter table public.transport_jobs
  drop constraint if exists transport_jobs_local_supplement_codes_agree,
  drop constraint if exists transport_jobs_local_supplement_codes_shape;

alter table public.transport_jobs
  drop column if exists local_supplement_codes,
  drop column if exists grande_ville_eligible;

alter table public.prescriptions
  drop column if exists maternity_date;

drop function if exists app.array_is_set(text[]);
