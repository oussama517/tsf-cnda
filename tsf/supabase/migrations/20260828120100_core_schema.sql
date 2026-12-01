-- =============================================================================
-- 20260828120100_core_schema
-- Sociétés, profils, activités, et fonctions de sécurité utilisées par la RLS.
-- Rollback : supabase/rollback/20260828120100_core_schema.sql
-- =============================================================================

-- ---------------------------------------------------------------------------
-- companies
-- `timezone` matérialise la journée métier. Le prototype iOS utilisait le fuseau
-- de l'appareil (Calendar.current) : le tableau de bord d'un chauffeur en
-- déplacement changeait donc de résultat. Le fuseau devient une propriété de la
-- société, avec Europe/Paris comme valeur initiale.
-- ---------------------------------------------------------------------------
create table if not exists public.companies (
  id          uuid primary key default gen_random_uuid(),
  name        text        not null check (length(btrim(name)) > 0),
  siret       text        not null unique check (siret ~ '^[0-9]{14}$'),
  address     text        not null check (length(btrim(address)) > 0),
  postal_code text        not null check (postal_code ~ '^[0-9]{5}$'),
  city        text        not null check (length(btrim(city)) > 0),
  timezone    text        not null default 'Europe/Paris',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

comment on column public.companies.siret is
  'Exactement 14 chiffres, sans séparateur. Le client normalise avant envoi.';
comment on column public.companies.timezone is
  'Fuseau de la journée métier, utilisé par public.dashboard_summary().';

-- ---------------------------------------------------------------------------
-- profiles
-- Le mot de passe et l'e-mail vivent dans auth.users, géré par GoTrue. `profiles`
-- ne contient donc aucun secret : c'est l'identité métier et le rattachement à
-- une société. Ce rattachement est la clé de toute l'isolation multi-société et
-- n'est jamais fourni par le client.
-- ---------------------------------------------------------------------------
create table if not exists public.profiles (
  id         uuid primary key references auth.users (id) on delete cascade,
  company_id uuid             not null references public.companies (id) on delete restrict,
  username   text,
  first_name text             not null check (length(btrim(first_name)) > 0),
  last_name  text             not null check (length(btrim(last_name)) > 0),
  phone      text             not null default '',
  role       public.user_role not null default 'driver',
  created_at timestamptz      not null default now(),
  updated_at timestamptz      not null default now(),
  constraint profiles_username_shape check (
    username is null or username ~ '^[a-z0-9._-]{3,32}$'
  )
);

-- Unicité insensible à la casse : le prototype accepte "demo" comme "DEMO".
create unique index if not exists profiles_username_lower_key
  on public.profiles (lower(username))
  where username is not null;

create index if not exists profiles_company_id_idx on public.profiles (company_id);

-- ---------------------------------------------------------------------------
-- company_activities
-- Remplace la colonne CSV `activitiesCSV` du modèle SwiftData par une vraie
-- table à clé composite, ce qui rend l'activité contrôlable et interrogeable.
-- ---------------------------------------------------------------------------
create table if not exists public.company_activities (
  company_id uuid                 not null references public.companies (id) on delete cascade,
  activity   public.activity_type not null,
  created_at timestamptz          not null default now(),
  primary key (company_id, activity)
);

-- ---------------------------------------------------------------------------
-- Fonctions de sécurité.
--
-- Elles sont SECURITY DEFINER pour deux raisons :
--   1. lire `profiles` sans repasser par la RLS, sinon la policy de `profiles`
--      s'appellerait elle-même (récursion infinie) ;
--   2. garantir que la société courante vient toujours du JWT, jamais d'un
--      paramètre client.
-- `search_path` est vidé et tous les noms sont qualifiés : aucune résolution de
-- nom ne peut être détournée par un schéma placé en tête de chemin.
-- ---------------------------------------------------------------------------
create or replace function app.current_company_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.company_id
  from public.profiles p
  where p.id = auth.uid()
$$;

create or replace function app.current_user_role()
returns public.user_role
language sql
stable
security definer
set search_path = ''
as $$
  select p.role
  from public.profiles p
  where p.id = auth.uid()
$$;

create or replace function app.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(app.current_user_role() = 'admin', false)
$$;

comment on function app.current_company_id() is
  'Société de l''utilisateur courant, déduite de auth.uid(). Unique source autorisée d''un company_id.';

revoke all on function app.current_company_id() from public;
revoke all on function app.current_user_role() from public;
revoke all on function app.is_admin() from public;
grant execute on function app.current_company_id() to authenticated, service_role;
grant execute on function app.current_user_role() to authenticated, service_role;
grant execute on function app.is_admin() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Triggers updated_at
-- ---------------------------------------------------------------------------
drop trigger if exists companies_touch_updated_at on public.companies;
create trigger companies_touch_updated_at
  before update on public.companies
  for each row execute function app.touch_updated_at();

drop trigger if exists profiles_touch_updated_at on public.profiles;
create trigger profiles_touch_updated_at
  before update on public.profiles
  for each row execute function app.touch_updated_at();
