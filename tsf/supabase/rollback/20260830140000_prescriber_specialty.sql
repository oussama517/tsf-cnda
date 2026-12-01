-- =============================================================================
-- Rollback de 20260830140000_prescriber_specialty.
--
-- Le commentaire de `companies.b2_software_name` n'est pas restauré : un
-- commentaire ne porte aucune donnée, et l'ancien était trompeur.
-- =============================================================================

alter table public.prescribers
  drop constraint if exists prescribers_specialty_shape;

alter table public.prescribers
  drop column if exists specialty;
