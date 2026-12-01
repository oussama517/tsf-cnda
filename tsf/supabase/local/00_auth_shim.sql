-- =============================================================================
-- SHIM D'AUTHENTIFICATION — DÉVELOPPEMENT ET TESTS UNIQUEMENT
-- =============================================================================
-- Ce fichier n'est PAS une migration et ne doit JAMAIS être appliqué à un projet
-- Supabase (local via `supabase start`, ou hébergé). Supabase fournit déjà le
-- schéma `auth`, les rôles et GoTrue.
--
-- Il existe pour une seule raison : permettre d'appliquer les migrations et de
-- prouver les policies RLS sur un PostgreSQL nu, sans Docker. Les définitions de
-- `auth.uid()` et `auth.role()` reproduisent fidèlement celles de Supabase afin
-- que les tests exercent exactement la même logique qu'en production.
-- =============================================================================

create schema if not exists auth;
create schema if not exists extensions;

create extension if not exists pgcrypto with schema extensions;

-- Rôles PostgREST. En Supabase ils préexistent ; ici on les crée si absents.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin noinherit bypassrls;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin nologin noinherit;
  end if;
end
$$;

-- Sous-ensemble de auth.users réellement utilisé par TSF.
create table if not exists auth.users (
  id                  uuid primary key default gen_random_uuid(),
  email               text unique,
  encrypted_password  text,
  email_confirmed_at  timestamptz,
  raw_user_meta_data  jsonb not null default '{}'::jsonb,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

-- Définitions identiques à celles livrées par Supabase.
create or replace function auth.uid()
returns uuid
language sql
stable
as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;

create or replace function auth.role()
returns text
language sql
stable
as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.role', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role')
  )::text
$$;

create or replace function auth.email()
returns text
language sql
stable
as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.email', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email')
  )::text
$$;

grant usage on schema auth to anon, authenticated, service_role;
grant usage on schema extensions to anon, authenticated, service_role;
grant select on auth.users to service_role;
