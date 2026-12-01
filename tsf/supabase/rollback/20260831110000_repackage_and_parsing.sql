-- =============================================================================
-- Rollback de 20260831110000_repackage_and_parsing.
--
-- Le lien entre un lot repris et celui qu'il remplace est perdu : deux lots
-- pour une même facture redeviennent indiscernables d'une double facturation.
-- =============================================================================

drop function if exists public.record_return_parsing(uuid, boolean, text, text);
drop function if exists public.repackage_batch(uuid, text);

alter table public.transmission_batches
  drop constraint if exists transmission_batches_repackage_not_self,
  drop constraint if exists transmission_batches_repackaged_from_fk;

alter table public.transmission_batches
  drop column if exists repackage_reason,
  drop column if exists repackaged_from;
