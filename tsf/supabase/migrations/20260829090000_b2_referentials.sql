-- =============================================================================
-- 20260829090000_b2_referentials
-- Référentiels exigés par le formulaire 606b-09/2025 : assurés, prescripteurs,
-- conducteurs, véhicules et barème tarifaire versionné.
-- Rollback : supabase/rollback/20260829090000_b2_referentials.sql
--
-- Migration ADDITIVE. Aucune table, aucune colonne, aucune donnée existante
-- n'est supprimée ni renommée.
--
-- Trois arbitrages actés ici, argumentés dans CLAUDE_HANDOFF/B2_FIELD_GAP.md :
--
--   1. L'assuré est une TABLE, pas des colonnes de `patients`. Un même assuré
--      couvre couramment plusieurs bénéficiaires d'une même famille ; en
--      colonnes, son NIR serait recopié à l'identique sur chaque fiche et
--      divergerait à la première correction.
--   2. Conducteurs et véhicules forment un RÉFÉRENTIEL, pas du texte libre.
--      Le 606b exige l'immatriculation et le n° ADS exacts : les ressaisir à
--      chaque trajet garantit la faute de frappe, et le rejet NOEMIE qui suit.
--   3. Le barème est VERSIONNÉ par date d'effet. Sans cela, un avenant tarifaire
--      rendrait une facture ancienne non régénérable à l'identique — ce que les
--      critères d'acceptation exigent explicitement.
-- =============================================================================

-- `btree_gist` permet à une contrainte d'exclusion de mêler égalité et
-- chevauchement d'intervalles. Elle interdit AU NIVEAU DU MOTEUR deux tarifs
-- concurrents pour un même code à une même date. Un contrôle applicatif serait
-- sujet aux courses ; une contrainte ne l'est pas.
create extension if not exists btree_gist with schema extensions;

-- ---------------------------------------------------------------------------
-- Types énumérés propres au 606b.
-- Codes en snake_case ASCII, contrat stable, sans libellé d'interface — même
-- convention que 20260828120000_extensions_and_enums.
-- ---------------------------------------------------------------------------
do $$
begin
  -- Sens du trajet. Le formulaire distingue explicitement aller et retour.
  if not exists (select 1 from pg_type where typname = 'transport_direction') then
    create type public.transport_direction as enum ('aller', 'retour');
  end if;

  -- Majoration « N » (nuit) ou « F » (dimanche et jours fériés) du formulaire.
  if not exists (select 1 from pg_type where typname = 'transport_surcharge') then
    create type public.transport_surcharge as enum ('aucune', 'nuit', 'ferie');
  end if;

  -- Les cinq lignes de la grille de tarification.
  if not exists (select 1 from pg_type where typname = 'invoice_line_code') then
    create type public.invoice_line_code as enum ('fx', 'kxn', 'sx1', 'pea', 'tmr');
  end if;

  if not exists (select 1 from pg_type where typname = 'invoice_forfait_kind') then
    create type public.invoice_forfait_kind as enum ('fx1', 'fx2');
  end if;

  if not exists (select 1 from pg_type where typname = 'invoice_advance_waiver') then
    create type public.invoice_advance_waiver as enum ('aucune', 'partielle', 'totale');
  end if;

  -- La structure du prescripteur s'identifie par AM, FINESS ou SIRET, jamais
  -- par les trois : le formulaire propose un choix exclusif.
  if not exists (select 1 from pg_type where typname = 'structure_identifier_kind') then
    create type public.structure_identifier_kind as enum ('am', 'finess', 'siret');
  end if;

  if not exists (select 1 from pg_type where typname = 'invoice_document_kind') then
    create type public.invoice_document_kind as enum ('principal', 'annexe');
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- Validation du NIR.
--
-- Le NIR n'est PAS contrôlé par une contrainte CHECK, et c'est délibéré.
-- PostgreSQL joint au message d'une violation de CHECK un DETAIL « Failing row
-- contains (…) » qui recopie la ligne entière dans le journal du serveur. Un
-- NIR mal saisi finirait donc en clair dans les logs, ce que
-- MANDATORY_B2_INVOICE.md interdit sans réserve.
--
-- Un trigger lève une exception qui ne cite aucune valeur. Même raisonnement
-- pour l'unicité plus bas : l'index porte sur md5(nir), si bien qu'une
-- violation d'unicité affiche une empreinte et non le numéro. Ce md5 est une
-- mesure d'hygiène de journalisation, pas un contrôle de sécurité : il ne
-- protège pas le NIR stocké, qui reste en clair dans la colonne et sous RLS.
--
-- Forme retenue : sexe (1 chiffre), année (2), mois (2), département (2, ou 2A
-- et 2B pour la Corse), commune (3), ordre (3), clé (2). Quinze caractères.
-- ---------------------------------------------------------------------------
create or replace function app.guard_nir()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_nir text := nullif(btrim(coalesce(new.nir, '')), '');
begin
  if v_nir is null then
    new.nir := null;
    return new;
  end if;

  v_nir := upper(replace(v_nir, ' ', ''));

  if v_nir !~ '^[1-8][0-9]{4}(2[AB]|[0-9]{2})[0-9]{8}$' then
    -- Aucune valeur n'est interpolée dans ce message, volontairement.
    raise exception 'invalid NIR format'
      using errcode = '22023', hint = 'invalid_nir';
  end if;

  new.nir := v_nir;
  return new;
end
$$;

comment on function app.guard_nir() is
  'Normalise et valide NIR sans jamais recopier sa valeur dans un message ou un journal.';

-- ---------------------------------------------------------------------------
-- insureds — zone « Assuré(e) » du formulaire.
-- Renseignée quand le bénéficiaire du transport n'est pas l'assuré lui-même.
-- ---------------------------------------------------------------------------
create table if not exists public.insureds (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid        not null references public.companies (id) on delete cascade,
  first_name text        not null check (length(btrim(first_name)) > 0),
  last_name  text        not null check (length(btrim(last_name)) > 0),
  birth_name text        not null default '',
  nir        text,
  birth_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, company_id)
);

drop trigger if exists insureds_guard_nir on public.insureds;
create trigger insureds_guard_nir
  before insert or update of nir on public.insureds
  for each row execute function app.guard_nir();

-- Unicité sur l'empreinte, jamais sur le numéro : voir la note de app.guard_nir().
create unique index if not exists insureds_company_nir_key
  on public.insureds (company_id, md5(nir))
  where nir is not null;

create index if not exists insureds_company_name_idx
  on public.insureds (company_id, last_name, first_name);

-- ---------------------------------------------------------------------------
-- prescribers — zone « Identification du prescripteur et de sa structure ».
-- ---------------------------------------------------------------------------
create table if not exists public.prescribers (
  id                        uuid not null default gen_random_uuid(),
  company_id                uuid not null references public.companies (id) on delete cascade,
  first_name                text not null default '',
  last_name                 text not null check (length(btrim(last_name)) > 0),
  am_number                 text not null default '',
  rpps                      text not null default '',
  structure_name            text not null default '',
  structure_identifier      text not null default '',
  structure_identifier_kind public.structure_identifier_kind,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  primary key (id),
  unique (id, company_id),
  constraint prescribers_am_shape    check (am_number = '' or am_number ~ '^[0-9]{9}$'),
  constraint prescribers_rpps_shape  check (rpps = '' or rpps ~ '^[0-9]{11}$'),
  -- Un identifiant de structure sans son type serait inexploitable au rendu :
  -- le formulaire coche AM, FINESS ou SIRET. Les deux vont donc ensemble.
  constraint prescribers_structure_identifier_typed check (
    (structure_identifier = '' and structure_identifier_kind is null)
    or (structure_identifier <> '' and structure_identifier_kind is not null)
  ),
  constraint prescribers_structure_identifier_shape check (
    structure_identifier = ''
    or (structure_identifier_kind = 'am'     and structure_identifier ~ '^[0-9]{9}$')
    or (structure_identifier_kind = 'finess' and structure_identifier ~ '^[0-9]{9}$')
    or (structure_identifier_kind = 'siret'  and structure_identifier ~ '^[0-9]{14}$')
  )
);

create unique index if not exists prescribers_company_rpps_key
  on public.prescribers (company_id, rpps)
  where rpps <> '';

create index if not exists prescribers_company_name_idx
  on public.prescribers (company_id, last_name, first_name);

-- ---------------------------------------------------------------------------
-- drivers — conducteur du trajet, rattaché au transport et non à la société.
-- `is_active` plutôt qu'une suppression : un conducteur parti reste cité par
-- les factures qu'il a portées, et un instantané doit rester régénérable.
-- ---------------------------------------------------------------------------
create table if not exists public.drivers (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid        not null references public.companies (id) on delete cascade,
  first_name     text        not null check (length(btrim(first_name)) > 0),
  last_name      text        not null check (length(btrim(last_name)) > 0),
  licence_number text        not null default '',
  profile_id     uuid,
  is_active      boolean     not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (id, company_id),
  -- Un conducteur peut correspondre à un utilisateur de l'application, sans
  -- que ce soit obligatoire : un intérimaire conduit sans compte TSF.
  foreign key (profile_id) references public.profiles (id) on delete set null
);

create index if not exists drivers_company_active_idx
  on public.drivers (company_id, is_active);

-- ---------------------------------------------------------------------------
-- vehicles — immatriculation et n° ADS, exigés au trajet par le formulaire.
-- ---------------------------------------------------------------------------
create table if not exists public.vehicles (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid        not null references public.companies (id) on delete cascade,
  registration text        not null check (length(btrim(registration)) > 0),
  ads_number   text        not null default '',
  is_tpmr      boolean     not null default false,
  is_active    boolean     not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (id, company_id),
  unique (company_id, registration)
);

comment on column public.vehicles.ads_number is
  'Numéro d''autorisation de stationnement, reporté tel quel sur le 606b.';

create index if not exists vehicles_company_active_idx
  on public.vehicles (company_id, is_active);

-- ---------------------------------------------------------------------------
-- company_tariffs — barème conventionnel, versionné par date d'effet.
--
-- `effective_to` est exclusive : un avenant applicable au 1er janvier ferme le
-- barème précédent au 1er janvier, sans trou ni recouvrement d'une journée.
-- ---------------------------------------------------------------------------
create table if not exists public.company_tariffs (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid                     not null references public.companies (id) on delete cascade,
  code           public.invoice_line_code not null,
  label          text                     not null default '',
  amount_cents   integer                  not null check (amount_cents >= 0),
  effective_from date                     not null,
  effective_to   date,
  created_at     timestamptz              not null default now(),
  updated_at     timestamptz              not null default now(),
  unique (id, company_id),
  constraint company_tariffs_range_order check (
    effective_to is null or effective_to > effective_from
  ),
  -- Deux barèmes ne peuvent pas se chevaucher pour un même code : la période
  -- applicable à une date donnée est toujours unique, donc le montant aussi.
  constraint company_tariffs_no_overlap exclude using gist (
    company_id with =,
    code with =,
    daterange(effective_from, effective_to, '[)') with &&
  )
);

create index if not exists company_tariffs_lookup_idx
  on public.company_tariffs (company_id, code, effective_from desc);

-- ---------------------------------------------------------------------------
-- Triggers updated_at
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array[
    'insureds', 'prescribers', 'drivers', 'vehicles', 'company_tariffs'
  ]
  loop
    execute format('drop trigger if exists %I on public.%I', target || '_touch_updated_at', target);
    execute format(
      'create trigger %I before update on public.%I for each row execute function app.touch_updated_at()',
      target || '_touch_updated_at', target
    );
  end loop;
end
$$;
