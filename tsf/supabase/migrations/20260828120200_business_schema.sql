-- =============================================================================
-- 20260828120200_business_schema
-- Tables métier : patients, transports, prescriptions, factures, lots, NOEMIE.
-- Rollback : supabase/rollback/20260828120200_business_schema.sql
--
-- Convention appliquée à toutes les tables de ce fichier :
--   * `company_id` obligatoire — c'est le pivot de la RLS ;
--   * `unique (id, company_id)` sur les tables parentes, afin que les tables
--     filles puissent porter une clé étrangère COMPOSITE. Une mission ne peut
--     alors pas référencer un patient d'une autre société, même si la RLS était
--     un jour mal configurée. La contrainte remplace un contrôle applicatif.
--   * `created_at` / `updated_at` avec trigger.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- patients
-- ---------------------------------------------------------------------------
create table if not exists public.patients (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid                         not null references public.companies (id) on delete cascade,
  first_name    text                         not null check (length(btrim(first_name)) > 0),
  last_name     text                         not null check (length(btrim(last_name)) > 0),
  phone         text                         not null default '',
  city          text                         not null default '',
  record_status public.patient_record_status not null default 'incomplet',
  created_at    timestamptz                  not null default now(),
  updated_at    timestamptz                  not null default now(),
  unique (id, company_id)
);

create index if not exists patients_company_name_idx
  on public.patients (company_id, last_name, first_name);

-- ---------------------------------------------------------------------------
-- shared_transport_groups
-- Le prototype identifiait un trajet partagé par une chaîne libre
-- (TransportJob.sharedGroup = "Groupe A"). Une table dédiée permet d'y attacher
-- une date et de compter les patients de façon fiable.
-- ---------------------------------------------------------------------------
create table if not exists public.shared_transport_groups (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid        not null references public.companies (id) on delete cascade,
  label        text        not null check (length(btrim(label)) > 0),
  scheduled_on date        not null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (id, company_id),
  unique (company_id, label, scheduled_on)
);

-- ---------------------------------------------------------------------------
-- transport_jobs
-- ---------------------------------------------------------------------------
create table if not exists public.transport_jobs (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid                    not null references public.companies (id) on delete cascade,
  patient_id          uuid                    not null,
  shared_group_id     uuid,
  transport_type      public.activity_type    not null,
  status              public.transport_status not null default 'planifie',
  origin_address      text                    not null check (length(btrim(origin_address)) > 0),
  destination_address text                    not null check (length(btrim(destination_address)) > 0),
  scheduled_at        timestamptz             not null,
  notes               text                    not null default '',
  created_at          timestamptz             not null default now(),
  updated_at          timestamptz             not null default now(),
  unique (id, company_id),
  foreign key (patient_id, company_id)
    references public.patients (id, company_id) on delete restrict,
  foreign key (shared_group_id, company_id)
    references public.shared_transport_groups (id, company_id) on delete set null
);

create index if not exists transport_jobs_company_scheduled_idx
  on public.transport_jobs (company_id, scheduled_at);
create index if not exists transport_jobs_company_status_idx
  on public.transport_jobs (company_id, status);
create index if not exists transport_jobs_shared_group_idx
  on public.transport_jobs (shared_group_id)
  where shared_group_id is not null;

-- ---------------------------------------------------------------------------
-- prescriptions
-- Dans le prototype, la prescription était deux colonnes optionnelles de
-- TransportJob (numéro + libellé d'état figé). Sans date de validité, l'état
-- "Expire bientôt" ne pouvait pas être recalculé : il était écrit en dur par le
-- seed. On stocke donc les faits (émission, validité, complétude) et l'état
-- devient un calcul déterministe — voir public.prescription_state().
-- ---------------------------------------------------------------------------
create table if not exists public.prescriptions (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid        not null references public.companies (id) on delete cascade,
  patient_id       uuid        not null,
  transport_job_id uuid,
  number           text        not null check (length(btrim(number)) > 0),
  issued_on        date        not null,
  valid_until      date,
  is_complete      boolean     not null default true,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (id, company_id),
  unique (company_id, number),
  constraint prescriptions_validity_order check (valid_until is null or valid_until >= issued_on),
  foreign key (patient_id, company_id)
    references public.patients (id, company_id) on delete restrict,
  foreign key (transport_job_id, company_id)
    references public.transport_jobs (id, company_id) on delete set null
);

create index if not exists prescriptions_company_validity_idx
  on public.prescriptions (company_id, valid_until);

-- ---------------------------------------------------------------------------
-- invoices
-- Montants en centimes entiers : aucun arrondi flottant ne peut s'introduire
-- dans un agrégat financier. Le prototype utilisait un Double ; la conversion
-- appartient au mapping iOS.
-- ---------------------------------------------------------------------------
create table if not exists public.invoices (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid                  not null references public.companies (id) on delete cascade,
  number           text                  not null check (length(btrim(number)) > 0),
  kind             public.invoice_kind   not null default 'transport',
  status           public.invoice_status not null default 'brouillon',
  title            text                  not null check (length(btrim(title)) > 0),
  amount_cents     bigint                not null check (amount_cents >= 0),
  transport_job_id uuid,
  issued_on        date                  not null default current_date,
  created_at       timestamptz           not null default now(),
  updated_at       timestamptz           not null default now(),
  unique (id, company_id),
  -- Numérotation unique par société, jamais globale.
  unique (company_id, number),
  -- Une facture libre est par définition détachée de tout transport.
  constraint invoices_free_has_no_job check (kind <> 'libre' or transport_job_id is null),
  foreign key (transport_job_id, company_id)
    references public.transport_jobs (id, company_id) on delete set null
);

create index if not exists invoices_company_status_idx
  on public.invoices (company_id, status);
create index if not exists invoices_company_kind_idx
  on public.invoices (company_id, kind);

-- ---------------------------------------------------------------------------
-- transmission_batches et table de liaison
-- ---------------------------------------------------------------------------
create table if not exists public.transmission_batches (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid               not null references public.companies (id) on delete cascade,
  number      text               not null check (length(btrim(number)) > 0),
  status      public.batch_status not null default 'prepare',
  prepared_at timestamptz        not null default now(),
  sent_at     timestamptz,
  created_at  timestamptz        not null default now(),
  updated_at  timestamptz        not null default now(),
  unique (id, company_id),
  unique (company_id, number),
  constraint batches_sent_at_requires_sent check (
    sent_at is null or status in ('envoye', 'accepte', 'rejete')
  )
);

-- `batch_status` est dupliqué ici depuis transmission_batches, et resynchronisé
-- par trigger. Cette dénormalisation assumée existe pour une seule raison :
-- elle permet l'index partiel unique ci-dessous, qui interdit *au niveau du
-- moteur* qu'une facture appartienne à deux lots actifs. Un contrôle applicatif
-- serait sujet aux courses ; un index ne l'est pas.
create table if not exists public.transmission_batch_invoices (
  batch_id     uuid                not null,
  invoice_id   uuid                not null,
  company_id   uuid                not null references public.companies (id) on delete cascade,
  batch_status public.batch_status not null,
  created_at   timestamptz         not null default now(),
  primary key (batch_id, invoice_id),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete cascade,
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade
);

-- Un lot rejeté relâche ses factures : elles redeviennent éligibles à un
-- nouveau lot. Tous les autres états retiennent la facture.
create unique index if not exists batch_invoices_single_active_batch
  on public.transmission_batch_invoices (invoice_id)
  where batch_status <> 'rejete';

create index if not exists batch_invoices_company_idx
  on public.transmission_batch_invoices (company_id);

create or replace function app.sync_batch_invoice_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  update public.transmission_batch_invoices
     set batch_status = new.status
   where batch_id = new.id
     and batch_status is distinct from new.status;
  return new;
end
$$;

comment on function app.sync_batch_invoice_status() is
  'Propage transmission_batches.status vers la table de liaison, qui porte l''index d''unicité des lots actifs.';

drop trigger if exists batches_sync_link_status on public.transmission_batches;
create trigger batches_sync_link_status
  after update of status on public.transmission_batches
  for each row execute function app.sync_batch_invoice_status();

-- ---------------------------------------------------------------------------
-- noemie_returns
-- Le prototype stockait une référence en texte libre mêlant "Lot 2026-044" et
-- "Facture F-2026-086". On la remplace par deux clés étrangères distinctes, dont
-- au moins une est renseignée.
-- ---------------------------------------------------------------------------
create table if not exists public.noemie_returns (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid                not null references public.companies (id) on delete cascade,
  number      text                not null check (length(btrim(number)) > 0),
  status      public.noemie_status not null,
  batch_id    uuid,
  invoice_id  uuid,
  received_on date                not null default current_date,
  label       text                not null default '',
  created_at  timestamptz         not null default now(),
  updated_at  timestamptz         not null default now(),
  unique (company_id, number),
  constraint noemie_targets_something check (batch_id is not null or invoice_id is not null),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete cascade,
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade
);

create index if not exists noemie_company_status_idx
  on public.noemie_returns (company_id, status);

-- ---------------------------------------------------------------------------
-- Triggers updated_at
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array[
    'patients', 'shared_transport_groups', 'transport_jobs',
    'prescriptions', 'invoices', 'transmission_batches', 'noemie_returns'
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
