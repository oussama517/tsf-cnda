-- =============================================================================
-- SHIM DE STOCKAGE — DÉVELOPPEMENT ET TESTS UNIQUEMENT
-- =============================================================================
-- Ce fichier n'est PAS une migration et ne doit JAMAIS être appliqué à un projet
-- Supabase (local via `supabase start`, ou hébergé). Supabase fournit déjà le
-- schéma `storage` et son service ; le shim entrerait en conflit.
--
-- POURQUOI IL EXISTE
--
-- Trois migrations déclarent des buckets privés et les policies qui les
-- cloisonnent par société : `20260830090000_invoice_document_storage` et
-- `20260830110000_signature_asset_storage`. Sur un PostgreSQL nu, elles
-- échouaient à la première ligne — « relation "storage.buckets" does not
-- exist » — et INTERROMPAIENT `db_reset.sh`. Toutes les migrations postérieures
-- restaient donc inappliquées en local : le référentiel de caisses, le
-- brouillon de facture B2, l'acheminement par référentiel. La base locale
-- s'arrêtait silencieusement trois migrations avant la fin.
--
-- CE QU'IL REPRODUIT, ET RIEN DE PLUS
--
-- Les deux tables que les migrations touchent, avec les seules colonnes
-- qu'elles nomment, plus la RLS sur `storage.objects` sans laquelle les
-- policies ne s'attacheraient à rien. Aucun comportement du service de
-- stockage n'est simulé : ce shim sert à prouver que les policies s'appliquent
-- et que les migrations passent, pas à stocker des fichiers.
-- =============================================================================

create schema if not exists storage;

-- Sous-ensemble de storage.buckets réellement écrit par les migrations.
create table if not exists storage.buckets (
  id                 text primary key,
  name               text not null,
  public             boolean not null default false,
  file_size_limit    bigint,
  allowed_mime_types text[],
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);

-- Sous-ensemble de storage.objects. Les policies des migrations ne lisent que
-- `bucket_id` et `name` ; les autres colonnes sont là pour que la table reste
-- reconnaissable si un test vient un jour y insérer une ligne.
create table if not exists storage.objects (
  id         uuid primary key default gen_random_uuid(),
  bucket_id  text references storage.buckets (id) on delete cascade,
  name       text,
  owner      uuid,
  metadata   jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists storage_objects_bucket_name_key
  on storage.objects (bucket_id, name);

-- Sans RLS activée, `create policy` réussit mais ne protège rien : les tests
-- d'isolation passeraient pour de mauvaises raisons.
alter table storage.objects enable row level security;

grant usage on schema storage to anon, authenticated, service_role;
grant select on storage.buckets to authenticated, service_role;
grant select, insert, update on storage.objects to authenticated;
grant all on storage.objects to service_role;
grant all on storage.buckets to service_role;
