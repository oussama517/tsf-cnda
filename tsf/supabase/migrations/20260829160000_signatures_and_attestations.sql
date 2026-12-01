-- =============================================================================
-- 20260829160000_signatures_and_attestations
-- Attestation de fin de transport, signature manuelle du transporteur par
-- facture, et actifs de signature à empreinte.
-- Rollback : supabase/rollback/20260829160000_signatures_and_attestations.sql
--
-- Migration ADDITIVE. Aucune colonne existante n'est supprimée ni renommée.
--
-- POURQUOI — quatre écarts constatés en auditant le schéma réel contre le
-- contrat de présentation de `PrototypeWorkflowStore` et `ACROFORM_FIELD_MAP.md` :
--
--   1. `transport_jobs` ne porte AUCUNE colonne d'attestation. L'écran de fin de
--      transport collecte lieu, date, impossibilité de signer et refus du
--      partage, et rien ne peut les recevoir.
--   2. Il n'existe aucune signature de transporteur propre à une facture. La
--      seule signature d'entreprise est `companies.signature_storage_path`,
--      permanente — précisément ce que la passation interdit d'utiliser comme
--      signature de facture.
--   3. `invoices.signed_city` / `signed_on` servent aujourd'hui le bloc
--      ENTREPRISE (validate_invoice les alimente depuis companies.signature_city)
--      alors que `signature_impossible` et la signature appartiennent au bloc
--      ATTESTATION DU PATIENT. Le formulaire porte deux « Fait à / Le »
--      distincts ; le schéma les confondait en un seul.
--   4. Le refus du transport partagé est porté par la facture, alors que
--      l'interface le collecte PAR TRANSPORT — et le cahier des charges
--      consolidé impose de scinder la facture quand une série mêle trajets
--      acceptés et refusés. C'est donc bien une propriété du trajet, dont la
--      facture doit être homogène.
-- =============================================================================

do $$
begin
  -- Le formulaire comporte trois volets identiques sur le fond ; un seul est
  -- actif sur un exemplaire donné.
  if not exists (select 1 from pg_type where typname = 'invoice_copy_kind') then
    create type public.invoice_copy_kind as enum ('organisme', 'assure', 'taxi');
  end if;

  if not exists (select 1 from pg_type where typname = 'signature_asset_kind') then
    create type public.signature_asset_kind as enum
      ('attestation_patient', 'signature_transporteur', 'cachet_societe');
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- signature_assets — les traits eux-mêmes, hors des tables métier.
--
-- Une signature est un FAIT : une fois recueillie, elle ne se modifie pas.
-- Aucune URL n'est stockée, seulement un chemin privé préfixé par la société et
-- l'empreinte du contenu. C'est cette empreinte, et non le tracé, qui entre dans
-- l'instantané — `B2_BACKEND_CONTRACT.md` l'exige explicitement.
-- ---------------------------------------------------------------------------
create table if not exists public.signature_assets (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid                        not null references public.companies (id) on delete cascade,
  kind         public.signature_asset_kind not null,
  storage_path text                        not null,
  sha256       text                        not null check (sha256 ~ '^[0-9a-f]{64}$'),
  byte_size    bigint                      not null check (byte_size > 0),
  captured_at  timestamptz                 not null default now(),
  created_at   timestamptz                 not null default now(),
  unique (id, company_id),
  -- Même garantie que pour les documents : la policy Storage à venir pourra
  -- isoler les sociétés sur le seul préfixe, sans reprise des chemins.
  constraint signature_assets_path_is_company_scoped
    check (storage_path like company_id::text || '/%')
);

create index if not exists signature_assets_company_kind_idx
  on public.signature_assets (company_id, kind);

comment on table public.signature_assets is
  'Actifs de signature et cachets. Contenu jamais journalisé ; seule l''empreinte circule.';

create or replace function app.forbid_signature_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a captured signature is immutable'
    using errcode = '23514', hint = 'signature_immutable';
end
$$;

drop trigger if exists signature_assets_immutable on public.signature_assets;
create trigger signature_assets_immutable
  before update or delete on public.signature_assets
  for each row execute function app.forbid_signature_mutation();

-- ---------------------------------------------------------------------------
-- transport_attestations — écart n° 1.
--
-- Une ligne par transport, jamais plus. Table dédiée plutôt que colonnes sur
-- `transport_jobs` : l'attestation est un ÉVÉNEMENT daté, qui peut ne pas
-- exister tant que la course n'est pas terminée, et qui doit se figer seul
-- quand la facture qui le porte est validée. Des colonnes nullables auraient
-- exprimé l'absence, mais pas le figement.
-- ---------------------------------------------------------------------------
create table if not exists public.transport_attestations (
  id                       uuid primary key default gen_random_uuid(),
  transport_job_id         uuid        not null,
  company_id               uuid        not null references public.companies (id) on delete cascade,
  place                    text        not null default '',
  attested_on              date,
  signature_asset_id       uuid,
  signature_impossible     boolean     not null default false,
  -- Le refus du transport partagé est recueilli à la fin de la course, avec
  -- l'attestation, comme le fait l'écran. La facture en hérite et doit rester
  -- homogène : voir le contrôle de complétude.
  shared_transport_refused boolean     not null default false,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  unique (transport_job_id),
  unique (id, company_id),
  foreign key (transport_job_id, company_id)
    references public.transport_jobs (id, company_id) on delete cascade,
  foreign key (signature_asset_id, company_id)
    references public.signature_assets (id, company_id) on delete restrict,
  -- Signer et déclarer l'impossibilité de signer sont contradictoires à
  -- l'impression.
  constraint transport_attestations_signature_exclusive
    check (not (signature_impossible and signature_asset_id is not null))
);

create index if not exists transport_attestations_company_idx
  on public.transport_attestations (company_id);

comment on table public.transport_attestations is
  'Attestation recueillie à la fin de chaque transport : lieu, date, signature du patient ou impossibilité, refus du transport partagé.';

-- ---------------------------------------------------------------------------
-- invoices — écarts n° 2 et n° 3.
--
-- `signed_city` et `signed_on` sont CONSERVÉS et deviennent explicitement le
-- bloc « Entreprise de taxi / Fait à / Le », ce que validate_invoice en faisait
-- déjà. Le bloc « Attestation de l'assuré(e) » reçoit ses propres lieu et date,
-- puisque le formulaire en imprime deux.
-- ---------------------------------------------------------------------------
alter table public.invoices
  add column if not exists invoice_copy                 public.invoice_copy_kind not null default 'organisme',
  add column if not exists company_signature_asset_id   uuid,
  add column if not exists company_signed_at            timestamptz,
  add column if not exists attestation_city             text not null default '',
  add column if not exists attestation_on               date,
  add column if not exists insured_signature_asset_id   uuid;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'invoices_company_signature_fk') then
    alter table public.invoices
      add constraint invoices_company_signature_fk
      foreign key (company_signature_asset_id, company_id)
      references public.signature_assets (id, company_id) on delete restrict;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'invoices_insured_signature_fk') then
    alter table public.invoices
      add constraint invoices_insured_signature_fk
      foreign key (insured_signature_asset_id, company_id)
      references public.signature_assets (id, company_id) on delete restrict;
  end if;

  -- Signature du patient et impossibilité de signer restent exclusives, quelle
  -- que soit la forme sous laquelle la signature est portée.
  if not exists (select 1 from pg_constraint where conname = 'invoices_insured_signature_exclusive') then
    alter table public.invoices
      add constraint invoices_insured_signature_exclusive
      check (not (signature_impossible and insured_signature_asset_id is not null));
  end if;

  -- Une signature de transporteur sans date, ou l'inverse, serait inexploitable
  -- au rendu.
  if not exists (select 1 from pg_constraint where conname = 'invoices_company_signature_dated') then
    alter table public.invoices
      add constraint invoices_company_signature_dated
      check (
        (company_signature_asset_id is null and company_signed_at is null)
        or (company_signature_asset_id is not null and company_signed_at is not null)
      );
  end if;
end
$$;

comment on column public.invoices.signed_city is
  'Bloc « Entreprise de taxi / Fait à ». Distinct de attestation_city, qui porte le « Fait à » de l''assuré.';
comment on column public.invoices.company_signature_asset_id is
  'Signature MANUELLE du transporteur, propre à cette facture. Jamais la signature permanente de companies.';
comment on column public.invoices.insured_signature_path is
  'Conservée pour compatibilité. La source de vérité devient insured_signature_asset_id, qui porte une empreinte.';

-- ---------------------------------------------------------------------------
-- Figement.
--
-- Une attestation appartenant à une facture validée ne bouge plus : elle a été
-- imprimée sur un document transmis.
-- ---------------------------------------------------------------------------
create or replace function app.guard_frozen_attestation()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_job uuid := case when tg_op = 'DELETE' then old.transport_job_id else new.transport_job_id end;
begin
  if exists (
    select 1
    from public.invoice_transports t
    join public.invoices i on i.id = t.invoice_id
    where t.transport_job_id = v_job
      and i.validated_at is not null
  ) then
    raise exception 'the attestation of a transport billed on a validated invoice is immutable'
      using errcode = '23514', hint = 'attestation_frozen';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end
$$;

drop trigger if exists transport_attestations_guard_frozen on public.transport_attestations;
create trigger transport_attestations_guard_frozen
  before insert or update or delete on public.transport_attestations
  for each row execute function app.guard_frozen_attestation();

drop trigger if exists transport_attestations_touch_updated_at on public.transport_attestations;
create trigger transport_attestations_touch_updated_at
  before update on public.transport_attestations
  for each row execute function app.touch_updated_at();

-- ---------------------------------------------------------------------------
-- RLS.
--
-- `signature_assets` est en INSERTION et LECTURE seules pour l'application : un
-- tracé se recueille, il ne se corrige pas. Le trigger d'immuabilité couvre
-- même un rôle privilégié.
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array['transport_attestations']
  loop
    execute format('alter table public.%I enable row level security', target);
    execute format('revoke all on public.%I from public, anon, authenticated', target);
    execute format('grant select, insert, update, delete on public.%I to authenticated', target);
    execute format('grant all on public.%I to service_role', target);

    execute format('drop policy if exists %I on public.%I', target || '_select_own', target);
    execute format($p$
      create policy %I on public.%I for select to authenticated
        using (company_id = app.current_company_id())
    $p$, target || '_select_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_insert_own', target);
    execute format($p$
      create policy %I on public.%I for insert to authenticated
        with check (company_id = app.current_company_id())
    $p$, target || '_insert_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_update_own', target);
    execute format($p$
      create policy %I on public.%I for update to authenticated
        using (company_id = app.current_company_id())
        with check (company_id = app.current_company_id())
    $p$, target || '_update_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_delete_own', target);
    execute format($p$
      create policy %I on public.%I for delete to authenticated
        using (company_id = app.current_company_id())
    $p$, target || '_delete_own', target);
  end loop;
end
$$;

alter table public.signature_assets enable row level security;
revoke all on public.signature_assets from public, anon, authenticated;
grant select, insert on public.signature_assets to authenticated;
grant all on public.signature_assets to service_role;

drop policy if exists signature_assets_select_own on public.signature_assets;
create policy signature_assets_select_own on public.signature_assets
  for select to authenticated
  using (company_id = app.current_company_id());

drop policy if exists signature_assets_insert_own on public.signature_assets;
create policy signature_assets_insert_own on public.signature_assets
  for insert to authenticated
  with check (company_id = app.current_company_id());
