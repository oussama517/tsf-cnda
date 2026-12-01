-- =============================================================================
-- 20260828120000_extensions_and_enums
-- Extensions, schéma privé `app`, types énumérés et trigger `updated_at`.
-- Rollback : supabase/rollback/20260828120000_extensions_and_enums.sql
-- =============================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------------
-- Schéma privé.
-- `app` porte les fonctions de sécurité appelées par les policies RLS. Il n'est
-- pas listé dans `api.schemas` de config.toml : PostgREST ne peut donc pas
-- l'exposer, et un client ne peut pas appeler ces fonctions directement.
-- ---------------------------------------------------------------------------
create schema if not exists app;

revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Types énumérés.
-- Les codes sont en snake_case ASCII et sont un contrat stable : ils ne portent
-- aucun libellé d'interface. La traduction vers les libellés français affichés
-- par l'application ("À venir", "À facturer"…) appartient à la couche iOS.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_type where typname = 'activity_type') then
    create type public.activity_type as enum ('taxi', 'ambulance', 'vsl');
  end if;

  if not exists (select 1 from pg_type where typname = 'user_role') then
    create type public.user_role as enum ('admin', 'manager', 'driver');
  end if;

  if not exists (select 1 from pg_type where typname = 'patient_record_status') then
    create type public.patient_record_status as enum ('complet', 'a_verifier', 'incomplet');
  end if;

  if not exists (select 1 from pg_type where typname = 'transport_status') then
    create type public.transport_status as enum ('planifie', 'en_cours', 'termine', 'annule');
  end if;

  if not exists (select 1 from pg_type where typname = 'prescription_state') then
    create type public.prescription_state as enum ('valide', 'a_completer', 'expire_bientot', 'expiree');
  end if;

  if not exists (select 1 from pg_type where typname = 'invoice_status') then
    create type public.invoice_status as enum
      ('brouillon', 'a_facturer', 'envoyee', 'payee', 'rejetee', 'annulee');
  end if;

  if not exists (select 1 from pg_type where typname = 'invoice_kind') then
    create type public.invoice_kind as enum ('transport', 'libre');
  end if;

  if not exists (select 1 from pg_type where typname = 'batch_status') then
    create type public.batch_status as enum ('prepare', 'envoye', 'accepte', 'rejete');
  end if;

  if not exists (select 1 from pg_type where typname = 'noemie_status') then
    create type public.noemie_status as enum ('accepte', 'rejet_a_traiter', 'traite');
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- Horodatage automatique.
-- `updated_at` sert aussi de jeton de concurrence optimiste : une mutation iOS
-- devra fournir l'`updated_at` qu'elle a lu pour éviter un écrasement silencieux.
-- ---------------------------------------------------------------------------
create or replace function app.touch_updated_at()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  new.updated_at := now();
  return new;
end
$$;

comment on function app.touch_updated_at() is
  'Trigger BEFORE UPDATE : force updated_at à now(), quoi qu''envoie le client.';
