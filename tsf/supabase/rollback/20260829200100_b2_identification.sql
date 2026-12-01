-- Rollback de 20260829200100_b2_identification.
-- Retire les colonnes d'identification B2 ajoutées pour l'assuré et l'émetteur.
--
-- Conséquence assumée : sans régime, caisse et centre portés par l'assuré, le
-- type 2 retombe sur les valeurs de la société, et les lots ne peuvent plus se
-- scinder par organisme débiteur comme la norme l'exige.

drop function if exists public.b2_identifier_is_valid(text);

alter table public.patients
  drop column if exists am_grand_regime,
  drop column if exists am_caisse,
  drop column if exists am_centre,
  drop column if exists insurance_nature,
  drop column if exists rights_proof_kind;

alter table public.companies
  drop column if exists b2_emitter_type,
  drop column if exists b2_emitter_number,
  drop column if exists b2_recipient_type,
  drop column if exists b2_centre_informatique,
  drop column if exists b2_software_name;
