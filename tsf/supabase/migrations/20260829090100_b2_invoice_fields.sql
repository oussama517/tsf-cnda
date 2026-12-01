-- =============================================================================
-- 20260829090100_b2_invoice_fields
-- Champs 606b ajoutés aux tables existantes, et tables de facturation détaillée.
-- Rollback : supabase/rollback/20260829090100_b2_invoice_fields.sql
--
-- Migration ADDITIVE. `add column if not exists` partout, aucune colonne
-- supprimée, aucun type modifié, aucune donnée réécrite.
--
-- Les colonnes réglementaires sont NULL ou vides par défaut, y compris celles
-- qu'exige le formulaire. C'est voulu : le schéma accepte un brouillon
-- incomplet, et c'est public.b2_invoice_readiness() qui refuse la validation en
-- désignant la fiche source à compléter. L'inverse — des NOT NULL partout —
-- rendrait impossible d'enregistrer un transport avant d'en connaître l'heure
-- d'arrivée, et ferait perdre le brouillon à chaque champ manquant.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- companies — zone « Entreprise de taxi », données fixes jamais ressaisies.
-- ---------------------------------------------------------------------------
alter table public.companies
  add column if not exists am_number             text  not null default '',
  add column if not exists b2_settings           jsonb not null default '{}'::jsonb,
  add column if not exists signature_city        text  not null default '',
  add column if not exists stamp_storage_path    text  not null default '',
  add column if not exists signature_storage_path text not null default '';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'companies_am_number_shape'
  ) then
    alter table public.companies
      add constraint companies_am_number_shape
      check (am_number = '' or am_number ~ '^[0-9]{9}$');
  end if;
end
$$;

comment on column public.companies.am_number is
  'Identifiant de facturation / numéro AM du transporteur, imprimé sur chaque 606b.';
comment on column public.companies.b2_settings is
  'Paramètres B2/SEFi de la structure. Aucun secret : les identifiants de télétransmission ne sont pas stockés ici.';
comment on column public.companies.stamp_storage_path is
  'Chemin du cachet dans le stockage privé de la société. Vide tant que rien n''est configuré.';

-- ---------------------------------------------------------------------------
-- patients — zone « Personne bénéficiaire du transport » et accident tiers.
-- ---------------------------------------------------------------------------
alter table public.patients
  add column if not exists birth_name               text not null default '',
  add column if not exists nir                      text,
  add column if not exists birth_date               date,
  add column if not exists payment_center           text not null default '',
  add column if not exists mutual_section           text not null default '',
  add column if not exists insured_id               uuid,
  add column if not exists third_party_accident     boolean not null default false,
  add column if not exists third_party_accident_on  date;

do $$
begin
  -- L'assuré doit appartenir à la même société que le bénéficiaire : clé
  -- étrangère COMPOSITE, comme partout ailleurs dans ce schéma.
  if not exists (select 1 from pg_constraint where conname = 'patients_insured_fk') then
    alter table public.patients
      add constraint patients_insured_fk
      foreign key (insured_id, company_id)
      references public.insureds (id, company_id) on delete set null;
  end if;

  -- Une date d'accident sans accident déclaré serait imprimée à tort sur le
  -- formulaire ; l'inverse laisserait une case cochée sans date.
  if not exists (select 1 from pg_constraint where conname = 'patients_accident_date_requires_flag') then
    alter table public.patients
      add constraint patients_accident_date_requires_flag
      check (third_party_accident or third_party_accident_on is null);
  end if;
end
$$;

drop trigger if exists patients_guard_nir on public.patients;
create trigger patients_guard_nir
  before insert or update of nir on public.patients
  for each row execute function app.guard_nir();

create unique index if not exists patients_company_nir_key
  on public.patients (company_id, md5(nir))
  where nir is not null;

create index if not exists patients_insured_idx
  on public.patients (insured_id)
  where insured_id is not null;

comment on column public.patients.insured_id is
  'NULL signifie que le bénéficiaire est lui-même l''assuré : le cas courant, qui ne coûte alors aucune ligne dans `insureds`.';

-- ---------------------------------------------------------------------------
-- prescriptions — prescripteur, caisse, exonération et retour PEC+.
-- ---------------------------------------------------------------------------
alter table public.prescriptions
  add column if not exists prescriber_id  uuid,
  add column if not exists online_number  text  not null default '',
  add column if not exists fund           text  not null default '',
  add column if not exists mutual         text  not null default '',
  add column if not exists exemption_code text  not null default '',
  add column if not exists coverage_rate  smallint,
  add column if not exists pec_payload    jsonb not null default '{}'::jsonb;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'prescriptions_prescriber_fk') then
    alter table public.prescriptions
      add constraint prescriptions_prescriber_fk
      foreign key (prescriber_id, company_id)
      references public.prescribers (id, company_id) on delete set null;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'prescriptions_coverage_rate_range') then
    alter table public.prescriptions
      add constraint prescriptions_coverage_rate_range
      check (coverage_rate is null or coverage_rate between 0 and 100);
  end if;
end
$$;

comment on column public.prescriptions.pec_payload is
  'Retour PEC+ conservé tel quel. Contient des données de droits : ne jamais le journaliser.';

-- ---------------------------------------------------------------------------
-- transport_jobs — zone « Transport effectué », la plus détaillée du formulaire.
--
-- `scheduled_at` reste l'horodatage de PLANIFICATION et continue d'alimenter le
-- tableau de bord. `departure_at` est l'heure RÉELLE de départ, la seule que le
-- 606b accepte. Les deux coexistent : un transport planifié à 10 h 00 et parti à
-- 10 h 12 doit garder ses deux vérités.
-- ---------------------------------------------------------------------------
alter table public.transport_jobs
  add column if not exists departure_at              timestamptz,
  add column if not exists arrival_at                timestamptz,
  add column if not exists direction                 public.transport_direction,
  add column if not exists origin_insee              text,
  add column if not exists destination_insee         text,
  add column if not exists origin_finess             text,
  add column if not exists destination_finess        text,
  add column if not exists surcharge_kind            public.transport_surcharge not null default 'aucune',
  add column if not exists passenger_count           smallint not null default 1,
  add column if not exists is_solo_long_distance     boolean  not null default false,
  add column if not exists shared_discount_percent   smallint not null default 0,
  add column if not exists distance_km               numeric(6,1),
  add column if not exists driver_id                 uuid,
  add column if not exists vehicle_id                uuid,
  add column if not exists empty_leg_hospitalisation boolean  not null default false,
  add column if not exists km_rate_cents             integer,
  add column if not exists local_supplement_cents    integer  not null default 0,
  add column if not exists toll_badge_number         text     not null default '',
  add column if not exists toll_cents                integer  not null default 0,
  add column if not exists is_tpmr                   boolean  not null default false;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_driver_fk') then
    alter table public.transport_jobs
      add constraint transport_jobs_driver_fk
      foreign key (driver_id, company_id)
      references public.drivers (id, company_id) on delete restrict;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_vehicle_fk') then
    alter table public.transport_jobs
      add constraint transport_jobs_vehicle_fk
      foreign key (vehicle_id, company_id)
      references public.vehicles (id, company_id) on delete restrict;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_timing_order') then
    alter table public.transport_jobs
      add constraint transport_jobs_timing_order
      check (departure_at is null or arrival_at is null or arrival_at >= departure_at);
  end if;

  -- Code commune INSEE : deux chiffres de département, ou 2A/2B pour la Corse,
  -- puis trois chiffres de commune.
  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_insee_shape') then
    alter table public.transport_jobs
      add constraint transport_jobs_insee_shape
      check (
        (origin_insee is null      or origin_insee      ~ '^([0-9]{2}|2[AB])[0-9]{3}$') and
        (destination_insee is null or destination_insee ~ '^([0-9]{2}|2[AB])[0-9]{3}$')
      );
  end if;

  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_finess_shape') then
    alter table public.transport_jobs
      add constraint transport_jobs_finess_shape
      check (
        (origin_finess is null      or origin_finess      ~ '^[0-9]{9}$') and
        (destination_finess is null or destination_finess ~ '^[0-9]{9}$')
      );
  end if;

  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_amounts_positive') then
    alter table public.transport_jobs
      add constraint transport_jobs_amounts_positive
      check (
        passenger_count >= 1
        and shared_discount_percent between 0 and 100
        and (distance_km is null or distance_km >= 0)
        and (km_rate_cents is null or km_rate_cents >= 0)
        and local_supplement_cents >= 0
        and toll_cents >= 0
      );
  end if;

  -- Un abattement de transport partagé sans groupe partagé n'a pas de sens, et
  -- serait imprimé sur le formulaire sans justification.
  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_shared_discount_needs_group') then
    alter table public.transport_jobs
      add constraint transport_jobs_shared_discount_needs_group
      check (shared_discount_percent = 0 or shared_group_id is not null);
  end if;
end
$$;

create index if not exists transport_jobs_driver_idx
  on public.transport_jobs (driver_id) where driver_id is not null;
create index if not exists transport_jobs_vehicle_idx
  on public.transport_jobs (vehicle_id) where vehicle_id is not null;

comment on column public.transport_jobs.departure_at is
  'Heure réelle de départ, imprimée sur le 606b. Distincte de scheduled_at, qui reste la planification.';

-- ---------------------------------------------------------------------------
-- invoices — tarification, dispense d'avance, attestation et signature.
-- ---------------------------------------------------------------------------
alter table public.invoices
  add column if not exists trip_count                smallint not null default 0,
  add column if not exists forfait_kind              public.invoice_forfait_kind,
  add column if not exists coverage_rate             smallint,
  add column if not exists advance_waiver            public.invoice_advance_waiver not null default 'aucune',
  add column if not exists direct_payment            boolean  not null default false,
  add column if not exists shared_transport_refused  boolean  not null default false,
  add column if not exists subrogation               boolean  not null default false,
  add column if not exists signed_city               text     not null default '',
  add column if not exists signed_on                 date,
  add column if not exists signature_impossible      boolean  not null default false,
  add column if not exists insured_signature_path    text     not null default '',
  add column if not exists validated_at              timestamptz;

-- Le nombre de feuillets ne se saisit pas : il se déduit. La page 1 porte
-- l'aller et le retour ; chaque feuillet d'annexe en détaille dix de plus.
-- Une colonne générée ne peut pas diverger de trip_count, contrairement à un
-- compteur entretenu à la main.
alter table public.invoices
  add column if not exists has_annex boolean
    generated always as (trip_count > 2) stored;

alter table public.invoices
  add column if not exists annex_sheet_count smallint
    generated always as (
      case when trip_count > 2
           then ceil((trip_count - 2)::numeric / 10)::smallint
           else 0::smallint end
    ) stored;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'invoices_trip_count_positive') then
    alter table public.invoices
      add constraint invoices_trip_count_positive check (trip_count >= 0);
  end if;

  if not exists (select 1 from pg_constraint where conname = 'invoices_coverage_rate_range') then
    alter table public.invoices
      add constraint invoices_coverage_rate_range
      check (coverage_rate is null or coverage_rate between 0 and 100);
  end if;

  -- Le formulaire oppose la signature de l'assuré à la case « impossibilité de
  -- signer ». Les deux ensemble seraient contradictoires à l'impression.
  if not exists (select 1 from pg_constraint where conname = 'invoices_signature_exclusive') then
    alter table public.invoices
      add constraint invoices_signature_exclusive
      check (not (signature_impossible and insured_signature_path <> ''));
  end if;
end
$$;

comment on column public.invoices.amount_cents is
  'Total de la facture. Devient dérivé dès qu''une ligne existe dans invoice_lines : voir app.recompute_invoice_totals().';
comment on column public.invoices.validated_at is
  'Horodatage du figement. Non NULL implique qu''un instantané existe et que la facture est immuable.';

-- ---------------------------------------------------------------------------
-- invoice_transports — une facture agrège un ou plusieurs trajets.
--
-- `invoices.transport_job_id` est CONSERVÉ : il reste la référence du cas
-- mono-trajet déjà utilisé par le seed et par l'application. Cette table le
-- généralise sans le contredire ; validate_invoice() vérifie leur cohérence.
--
-- `invoice_status` est dénormalisé et resynchronisé par trigger, exactement
-- comme transmission_batch_invoices porte `batch_status`, et pour la même
-- raison : il permet l'index partiel unique ci-dessous, qui interdit au moteur
-- qu'un même trajet soit facturé deux fois. Une facture annulée relâche ses
-- trajets, qui redeviennent facturables.
-- ---------------------------------------------------------------------------
create table if not exists public.invoice_transports (
  invoice_id       uuid                  not null,
  transport_job_id uuid                  not null,
  company_id       uuid                  not null references public.companies (id) on delete cascade,
  leg_position     smallint              not null check (leg_position >= 1),
  invoice_status   public.invoice_status not null,
  created_at       timestamptz           not null default now(),
  primary key (invoice_id, transport_job_id),
  unique (invoice_id, leg_position),
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade,
  foreign key (transport_job_id, company_id)
    references public.transport_jobs (id, company_id) on delete restrict
);

create unique index if not exists invoice_transports_single_active_invoice
  on public.invoice_transports (transport_job_id)
  where invoice_status <> 'annulee';

create index if not exists invoice_transports_company_idx
  on public.invoice_transports (company_id);

-- ---------------------------------------------------------------------------
-- invoice_lines — la grille de tarification : cinq codes, trois colonnes.
--
-- La contrainte d'équilibre est le cœur du critère « les totaux et parts se
-- recoupent exactement en centimes ». Elle est vérifiée ligne à ligne, donc
-- aussi sur la somme : aucun écart d'arrondi ne peut apparaître, puisqu'aucun
-- flottant n'intervient.
-- ---------------------------------------------------------------------------
create table if not exists public.invoice_lines (
  id              uuid primary key default gen_random_uuid(),
  invoice_id      uuid                     not null,
  company_id      uuid                     not null references public.companies (id) on delete cascade,
  code            public.invoice_line_code not null,
  base_cents      bigint                   not null check (base_cents >= 0),
  organisme_cents bigint                   not null default 0 check (organisme_cents >= 0),
  insured_cents   bigint                   not null default 0 check (insured_cents >= 0),
  created_at      timestamptz              not null default now(),
  updated_at      timestamptz              not null default now(),
  unique (invoice_id, code),
  unique (id, company_id),
  constraint invoice_lines_parts_balance
    check (base_cents = organisme_cents + insured_cents),
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade
);

create index if not exists invoice_lines_company_idx
  on public.invoice_lines (company_id);

comment on constraint invoice_lines_parts_balance on public.invoice_lines is
  'Dépense réelle = part organisme + part assuré. Recoupement exigé par MANDATORY_B2_INVOICE.md, garanti en centimes entiers.';

-- ---------------------------------------------------------------------------
-- b2_invoice_snapshots — l'instantané figé à la validation.
--
-- Une seule ligne par facture, jamais modifiable, jamais supprimable. C'est
-- elle, et elle seule, qui rend une facture validée régénérable à l'identique :
-- si la société change d'adresse ou si un tarif est révisé le lendemain, le
-- document reproduit reste celui qui a été transmis.
-- ---------------------------------------------------------------------------
create table if not exists public.b2_invoice_snapshots (
  id           uuid primary key default gen_random_uuid(),
  invoice_id   uuid        not null,
  company_id   uuid        not null references public.companies (id) on delete cascade,
  form_version text        not null default '606b-09/2025',
  payload      jsonb       not null,
  created_at   timestamptz not null default now(),
  unique (invoice_id),
  unique (id, company_id),
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade
);

comment on table public.b2_invoice_snapshots is
  'Instantané immuable des données au moment de la validation. Contient NIR et données de droits : ne jamais le journaliser.';

create or replace function app.forbid_snapshot_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a B2 snapshot is immutable'
    using errcode = '23514', hint = 'snapshot_immutable';
end
$$;

drop trigger if exists b2_snapshots_immutable on public.b2_invoice_snapshots;
create trigger b2_snapshots_immutable
  before update or delete on public.b2_invoice_snapshots
  for each row execute function app.forbid_snapshot_mutation();

-- ---------------------------------------------------------------------------
-- invoice_documents — PDF produit, son empreinte et ses feuillets.
--
-- Le stockage n'est pas activé dans config.toml : `storage_path` est pour
-- l'instant un chemin logique. Le préfixe par company_id est imposé dès
-- maintenant par contrainte, pour que la policy Storage à venir puisse isoler
-- les sociétés sur le seul préfixe, sans migration de chemins.
-- ---------------------------------------------------------------------------
create table if not exists public.invoice_documents (
  id           uuid primary key default gen_random_uuid(),
  invoice_id   uuid                          not null,
  company_id   uuid                          not null references public.companies (id) on delete cascade,
  kind         public.invoice_document_kind  not null,
  sheet_number smallint                      not null default 1 check (sheet_number >= 1),
  storage_path text                          not null,
  sha256       text                          not null check (sha256 ~ '^[0-9a-f]{64}$'),
  page_count   smallint                      not null check (page_count >= 1),
  byte_size    bigint                        not null check (byte_size > 0),
  created_at   timestamptz                   not null default now(),
  updated_at   timestamptz                   not null default now(),
  unique (invoice_id, kind, sheet_number),
  constraint invoice_documents_path_is_company_scoped
    check (storage_path like company_id::text || '/%'),
  -- Le feuillet principal est unique par définition ; les annexes se numérotent.
  constraint invoice_documents_single_main
    check (kind <> 'principal' or sheet_number = 1),
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade
);

create index if not exists invoice_documents_company_idx
  on public.invoice_documents (company_id);

comment on column public.invoice_documents.sha256 is
  'Empreinte du PDF produit. Permet de prouver qu''un document régénéré est identique au document transmis.';

-- ---------------------------------------------------------------------------
-- Triggers updated_at
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array['invoice_lines', 'invoice_documents']
  loop
    execute format('drop trigger if exists %I on public.%I', target || '_touch_updated_at', target);
    execute format(
      'create trigger %I before update on public.%I for each row execute function app.touch_updated_at()',
      target || '_touch_updated_at', target
    );
  end loop;
end
$$;
