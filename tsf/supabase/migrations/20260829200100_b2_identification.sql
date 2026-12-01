-- =============================================================================
-- 20260829200100_b2_identification
-- Les identifiants que la norme B2 exige et que le schéma n'avait pas.
-- Rollback : supabase/rollback/20260829200100_b2_identification.sql
--
-- La lecture de la norme juin 2007 révèle des données obligatoires absentes du
-- modèle : le régime, la caisse et le centre gestionnaires de l'assuré, la
-- nature d'assurance, la nature de la pièce justificative des droits, et
-- l'identification de l'émetteur et du destinataire du fichier.
--
-- Le régime, la caisse et le centre appartiennent à l'ASSURÉ, pas à la société :
-- deux patients d'un même transporteur relèvent d'organismes différents, et la
-- norme impose d'ailleurs de scinder les lots par organisme débiteur. Les
-- placer sur `companies` aurait produit des factures adressées au mauvais
-- organisme dès le deuxième patient.
-- =============================================================================

alter table public.patients
  add column if not exists am_grand_regime    text not null default '',
  add column if not exists am_caisse          text not null default '',
  add column if not exists am_centre          text not null default '',
  -- 10 maladie · 13 régime local Alsace-Moselle · 30 maternité · 41 accident du
  -- travail · 90 prévention maladie.
  add column if not exists insurance_nature   text not null default '10',
  -- Annexe 8 : 0 aucune · 1 attestation · 2 ouverture de droits · 3 prise en
  -- charge · 4 carte Vitale.
  add column if not exists rights_proof_kind  text not null default '4';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'patients_am_codes_shape') then
    alter table public.patients
      add constraint patients_am_codes_shape
      check (
        (am_grand_regime = '' or am_grand_regime ~ '^[0-9]{2}$')
        and (am_caisse = '' or am_caisse ~ '^[0-9]{3}$')
        and (am_centre = '' or am_centre ~ '^[0-9]{4}$')
        and insurance_nature in ('10', '13', '30', '41', '90')
        and rights_proof_kind in ('0', '1', '2', '3', '4')
      );
  end if;
end
$$;

comment on column public.patients.am_grand_regime is
  'Grand régime de l''assuré, annexe 2 de la norme B2. Type 2 positions 49-50.';
comment on column public.patients.insurance_nature is
  'Nature d''assurance, type 2 positions 77-78. Le cas 16 du cahier de test CNDA exige la maternité, et non la maladie.';

-- ---------------------------------------------------------------------------
-- Identification de l'émetteur et acheminement du fichier.
-- ---------------------------------------------------------------------------
alter table public.companies
  -- Annexe 1 : TP pour un partenaire de santé autre qu'établissement.
  add column if not exists b2_emitter_type        text not null default 'TP',
  add column if not exists b2_emitter_number      text not null default '',
  -- Annexe 1 : CP pour une CPAM.
  add column if not exists b2_recipient_type      text not null default 'CP',
  -- Annexe 3. Le volet technique impose « 000 » pendant les tests CNDA.
  add column if not exists b2_centre_informatique text not null default '000',
  add column if not exists b2_software_name       text not null default 'TSF';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'companies_b2_routing_shape') then
    alter table public.companies
      add constraint companies_b2_routing_shape
      check (
        b2_emitter_type in ('TP', 'TE', 'SI', 'OT')
        and length(b2_recipient_type) = 2
        and b2_centre_informatique ~ '^[0-9]{3}$'
      );
  end if;
end
$$;

comment on column public.companies.b2_emitter_number is
  'Numéro national d''identification du partenaire de santé et sa clé. Type 000 positions 6-19. Vide : le numéro AM sert de repli.';

-- ---------------------------------------------------------------------------
-- Contrôle de la clé des identifiants.
--
-- Un numéro dont la clé est fausse fait rejeter la facture par le serveur
-- central, plusieurs jours après l'envoi. Le vérifier à la saisie coûte une
-- fonction ; ne pas le vérifier coûte un aller-retour.
-- ---------------------------------------------------------------------------
create or replace function public.b2_identifier_is_valid(p_number text)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$
  select case
    when coalesce(btrim(p_number), '') = '' then true
    when p_number !~ '^[0-9]{9}$' then false
    else substring(p_number from 9 for 1)::integer
         = app.b2_identifier_key(substring(p_number from 1 for 8))
  end
$$;

comment on function public.b2_identifier_is_valid(text) is
  'Vérifie la clé d''un numéro d''identification à neuf chiffres selon l''annexe 5 de la norme B2.';

revoke all on function public.b2_identifier_is_valid(text) from public, anon;
grant execute on function public.b2_identifier_is_valid(text) to authenticated, service_role;
