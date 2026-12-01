-- =============================================================================
-- 20260830140000_prescriber_specialty
-- La spécialité du prescripteur cesse d'être une donnée qu'on ne sait pas ranger.
-- Rollback : supabase/rollback/20260830140000_prescriber_specialty.sql
--
-- POURQUOI
--
-- Le plan des enregistrements porte déjà la zone : `('2',
-- 'specialite_prescripteur', 113, 2, 'N')`, confirmée contre la norme B2 de juin
-- 2007. Rien ne l'alimente, faute de colonne pour la stocker. Le mémento du
-- cahier de test CNDA v03.00.00 impose pourtant la spécialité « 01 » pour le
-- prescripteur GENE Alin : sans elle, deux caractères numériques obligatoires
-- partent à zéro.
--
-- La colonne est ajoutée ici ; son écriture dans le type 2 se fera dans la
-- réécriture consolidée de `b2_flow()`. `create or replace` exige le corps
-- entier d'une fonction : cette fonction en compte cinq cents lignes, et le
-- dépôt en porte déjà trois copies successives. En produire une quatrième pour
-- deux caractères, puis une cinquième pour la part complémentaire, rendrait
-- l'historique illisible. Les changements du générateur sont donc regroupés.
--
-- Migration ADDITIVE : `add column if not exists`, aucune colonne supprimée,
-- aucune valeur existante réécrite.
-- =============================================================================

alter table public.prescribers
  add column if not exists specialty text not null default '';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'prescribers_specialty_shape') then
    alter table public.prescribers
      add constraint prescribers_specialty_shape
      check (specialty = '' or specialty ~ '^[0-9]{2}$');
  end if;
end
$$;

comment on column public.prescribers.specialty is
  'Code spécialité du prescripteur, deux chiffres. Type 2 positions 113-114. Vide tant qu''il n''est pas connu : un code inventé vaudrait moins que zéro.';

-- ---------------------------------------------------------------------------
-- La zone de message du type 000 porte le nom ET la version.
--
-- Le volet technique des tests à distance (§ 1.2.4) est explicite : « Type 000
-- Champ "Zone de message" (pos 92-128) : Nom du logiciel et N° de version
-- complet ». `b2_software_name` alimente déjà cette zone ; son intitulé laissait
-- croire qu'elle n'attendait que le nom, ce qui aurait fait partir « TSF » seul
-- et rendu les flux non identifiables par le CNDA. Rien à changer au générateur,
-- tout à préciser au commentaire.
-- ---------------------------------------------------------------------------
comment on column public.companies.b2_software_name is
  'Contenu de la zone de message du type 000, positions 92-128 : nom du logiciel SUIVI de son numéro de version complet, par exemple « TSF 1.0 ». Volet technique CNDA § 1.2.4.';
