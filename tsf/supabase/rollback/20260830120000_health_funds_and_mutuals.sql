-- Rollback de 20260830120000_health_funds_and_mutuals.
--
-- ATTENTION : détruit les référentiels de caisses et de mutuelles, et les
-- rattachements des prescriptions. Après ce rollback, l'acheminement du type 2
-- retombe sur les codes saisis fiche par fiche dans `patients.am_*`, et les
-- zones « type de contrat OC » et « numéro OC » redeviennent blanches.
--
-- À appliquer APRÈS le rollback de 20260830120100 : le générateur B2 lit
-- `app.invoice_routing`, qui interroge ces deux tables.
--
-- Les colonnes `prescriptions.fund` et `prescriptions.mutual` sont CONSERVÉES.
-- Elles portent les libellés que les instantanés de factures validées
-- reprennent, et les supprimer rendrait ces documents inexplicables.

drop function if exists app.invoice_routing(uuid);

alter table public.prescriptions
  drop constraint if exists prescriptions_health_fund_fk,
  drop constraint if exists prescriptions_mutual_fk;

alter table public.prescriptions
  drop column if exists health_fund_id,
  drop column if exists mutual_id;

drop table if exists public.mutuals cascade;
drop table if exists public.health_funds cascade;
