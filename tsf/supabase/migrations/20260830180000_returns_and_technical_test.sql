-- =============================================================================
-- 20260830180000_returns_and_technical_test
-- Le fichier du test technique, et le journal des retours de la plateforme.
-- Rollback : supabase/rollback/20260830180000_returns_and_technical_test.sql
--
-- CE QUE LE CNDA DEMANDE, ET CE QUI MANQUAIT
--
-- Test technique « Gestion des messages de service » :
--
--   « Réaliser une facture. La mettre en lot et en fichier. Modifier le numéro
--     d'émetteur (Type 0 Pos. 6-19) en le remplaçant par XXXXXXXXXXXXXX.
--     Transmettre le flux. Récupérer dans la BAL de l'émetteur le message de
--     service de type 2111 retourné. Fournir la copie écran montrant la
--     récupération de ce message et son intégration dans le logiciel.
--     Expliquer la gestion de ce type de retour. »
--
-- Rien de tout cela n'existait. L'enregistrement d'un retour se résumait à
-- saisir un numéro à la main dans une boîte de dialogue : ni le fichier reçu,
-- ni sa nature, ni son rattachement au lot n'étaient conservés. Impossible de
-- montrer une « intégration ».
--
-- CE QUE CETTE MIGRATION APPORTE, ET CE QU'ELLE N'APPORTE PAS
--
-- Elle apporte : le fichier volontairement altéré du test technique, une table
-- des fichiers retours reçus, leur rattachement automatique au lot d'origine,
-- et le rapprochement des RSP avec les factures transmises.
--
-- Elle N'APPORTE PAS le transport SMTP vers le Réseau SESAM-Vitale, qui exige
-- un accès réseau au RSV depuis le serveur. Le fichier se produit, s'exporte et
-- s'importe ; son acheminement reste manuel tant que cet accès n'est pas tranché.
--
-- Elle n'analyse pas non plus le contenu des RSP champ par champ : le format
-- détaillé vit dans ETS-DT-003, absent du dossier. Ce qui est lu l'est depuis
-- le plan des enregistrements déjà confirmé — l'en-tête de type 000 — et rien
-- n'est deviné au-delà.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. LE FICHIER DU TEST TECHNIQUE
--
-- Le numéro d'émetteur occupe les positions 6 à 19 du type 000, soit
-- exactement quatorze caractères — la longueur du XXXXXXXXXXXXXX demandé. Ce
-- n'est pas une coïncidence : le CNDA a dimensionné sa consigne sur la zone.
--
-- POURQUOI CE FICHIER N'EST PAS STOCKÉ
--
-- `transmission_files` est immuable et n'admet qu'un fichier par lot : c'est ce
-- qui garantit que l'empreinte conservée est celle qui est partie. Y ranger un
-- fichier volontairement faux abîmerait cette garantie. Le fichier du test
-- technique est donc DÉRIVÉ à la demande, jamais conservé — on le produit, on
-- l'exporte, on l'envoie, et le lot garde son fichier authentique.
--
-- Il n'est produit qu'en MODE TEST. Un émetteur falsifié envoyé en production
-- serait rejeté par le frontal et polluerait la boîte aux lettres d'un
-- établissement réel.
-- ---------------------------------------------------------------------------
create or replace function public.b2_technical_test_file(p_batch_id uuid)
returns table (
  filename     text,
  content      text,
  record_count integer,
  altered_from text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_comp    public.companies;
  v_batch   public.transmission_batches;
  v_file    public.transmission_files;
  v_head    text;
  v_rest    text;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  select * into v_comp from public.companies c where c.id = v_company;
  if not v_comp.b2_test_mode then
    raise exception 'the technical test file cannot be produced outside test mode'
      using errcode = '23514', hint = 'technical_test_outside_test_mode';
  end if;

  select * into v_file from public.transmission_files f where f.batch_id = p_batch_id;
  if not found then
    raise exception 'no B2 file has been produced for this batch'
      using errcode = 'P0002', hint = 'b2_file_missing';
  end if;

  -- Seul l'en-tête est altéré : le reste du fichier part tel qu'il a été
  -- produit. C'est bien le type 000 que le frontal contrôle en premier, et
  -- c'est son rejet qui déclenche le message de service attendu.
  v_head := split_part(v_file.content, E'\n', 1);
  v_rest := substring(v_file.content from length(v_head) + 2);

  return query select
    replace(v_file.filename, '.b2', '-TECH.b2'),
    app.b2_set(v_head, '000', 'numero_emetteur', repeat('X', 14))
      || case when v_rest = '' then '' else E'\n' || v_rest end,
    v_file.record_count,
    btrim(substring(v_head from 6 for 14));
end
$$;

comment on function public.b2_technical_test_file(uuid) is
  'Fichier du test technique CNDA : le fichier du lot, dont le seul numéro d''émetteur du type 000 (positions 6-19) est remplacé par XXXXXXXXXXXXXX. Dérivé à la demande, jamais conservé, et refusé hors mode test.';

revoke all on function public.b2_technical_test_file(uuid) from public, anon;
grant execute on function public.b2_technical_test_file(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. LE JOURNAL DES FICHIERS RETOURS
--
-- Le volet technique distingue deux catégories, et elles n'ont pas le même
-- effet :
--
--   * les MESSAGES DE SERVICE — rejet global du message : erreur de
--     chiffrement, virus, incohérence d'en-tête SMTP, contenu incorrect des
--     types 000 et 999. Le lot entier est perdu, il faut le renvoyer.
--   * les RSP — références NOEMIE 531 (paiement) et 900 (rejet ou
--     signalement). Ils portent sur les factures, une par une.
--
-- Le fichier reçu est CONSERVÉ TEL QUEL. C'est lui la preuve à joindre au
-- dossier, et le reformuler en colonnes le rendrait invérifiable.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_type where typname = 'return_file_kind') then
    create type public.return_file_kind as enum ('message_service', 'rsp');
  end if;
end
$$;

create table if not exists public.return_files (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null default app.current_company_id()
                    references public.companies (id) on delete cascade,
  kind         public.return_file_kind not null,
  -- 2111 pour un message de service, 531 ou 900 pour un RSP. La forme est
  -- contrôlée, la valeur ne l'est pas : le CNDA peut en publier d'autres.
  reference    text not null default '' check (reference = '' or reference ~ '^[0-9]{3,4}$'),
  filename     text not null check (btrim(filename) <> ''),
  content      text not null,
  sha256       text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  -- Rattachement au lot, résolu depuis l'identification de fichier du type 000
  -- quand elle est lisible. Null quand le retour ne se rattache à rien de connu
  -- — ce qui doit rester visible plutôt que d'être deviné.
  batch_id     uuid,
  received_at  timestamptz not null default now(),
  -- Horodatage de la prise en compte par un utilisateur. C'est lui qui
  -- matérialise « l'intégration dans le logiciel » que le CNDA veut voir.
  acknowledged_at timestamptz,
  created_at   timestamptz not null default now(),
  unique (company_id, sha256),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete set null
);

create index if not exists return_files_company_received_idx
  on public.return_files (company_id, received_at desc);

comment on table public.return_files is
  'Fichiers retours relevés dans la boîte aux lettres de l''émetteur : messages de service et RSP NOEMIE. Le contenu est conservé tel quel — c''est la pièce du dossier de conformité.';
comment on column public.return_files.acknowledged_at is
  'Prise en compte par l''utilisateur. Matérialise « l''intégration dans le logiciel » exigée par le test technique du cahier de test.';

-- Un fichier retour ne se réécrit pas : il constate ce que la plateforme a
-- renvoyé. Seule la prise en compte peut évoluer.
create or replace function app.forbid_return_file_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'a return file cannot be deleted'
      using errcode = '23514', hint = 'return_file_frozen';
  end if;
  if (to_jsonb(old) - 'acknowledged_at') is distinct from (to_jsonb(new) - 'acknowledged_at') then
    raise exception 'a return file is read-only except for its acknowledgement'
      using errcode = '23514', hint = 'return_file_frozen';
  end if;
  return new;
end
$$;

drop trigger if exists return_files_immutable on public.return_files;
create trigger return_files_immutable
  before update or delete on public.return_files
  for each row execute function app.forbid_return_file_mutation();

alter table public.return_files enable row level security;
revoke all on public.return_files from public, anon, authenticated;
grant select, insert, update (acknowledged_at) on public.return_files to authenticated;
grant all on public.return_files to service_role;

drop policy if exists return_files_select_own on public.return_files;
create policy return_files_select_own on public.return_files
  for select to authenticated using (company_id = app.current_company_id());

drop policy if exists return_files_insert_own on public.return_files;
create policy return_files_insert_own on public.return_files
  for insert to authenticated with check (company_id = app.current_company_id());

drop policy if exists return_files_update_own on public.return_files;
create policy return_files_update_own on public.return_files
  for update to authenticated
  using (company_id = app.current_company_id())
  with check (company_id = app.current_company_id());

-- ---------------------------------------------------------------------------
-- 3. L'IMPORT D'UN FICHIER RETOUR
--
-- Le rattachement au lot passe par l'identification de fichier du type 000,
-- positions 50 à 55 — la même zone que le plan de tests du CNDA fait recopier
-- dans sa colonne « ID Fichier B2 ». C'est le seul lien que le format garantit,
-- et il suffit : le rang du lot y est écrit à l'émission.
--
-- Idempotent par l'empreinte : relever deux fois la même boîte aux lettres ne
-- crée pas deux lignes.
-- ---------------------------------------------------------------------------
create or replace function public.import_return_file(
  p_filename  text,
  p_content   text,
  p_kind      public.return_file_kind,
  p_reference text default ''
)
returns public.return_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_sha     text;
  v_head    text;
  v_ident   text;
  v_batch   uuid;
  v_row     public.return_files;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if coalesce(btrim(p_content), '') = '' then
    raise exception 'an empty return file carries nothing'
      using errcode = '22023', hint = 'empty_return_file';
  end if;

  v_sha := encode(extensions.digest(p_content, 'sha256'), 'hex');

  select * into v_row from public.return_files r
  where r.company_id = v_company and r.sha256 = v_sha;
  if found then
    return v_row;                 -- déjà relevé : rien à recréer
  end if;

  -- Identification de fichier, type 000 positions 50-55. Elle n'est lue que si
  -- la première ligne a bien la largeur d'un enregistrement B2 : un fichier
  -- illisible se range sans rattachement plutôt que de se rattacher au hasard.
  v_head := split_part(p_content, E'\n', 1);
  if length(v_head) >= 55 then
    v_ident := btrim(substring(v_head from 50 for 6));
    if v_ident <> '' then
      -- Le rang est comparé comme un NOMBRE et non comme une chaîne : la zone
      -- est cadrée à gauche et complétée d'espaces, le numéro de lot porte ses
      -- zéros de tête, et « 042 » doit retrouver « LOT-2026-042 ».
      select b.id into v_batch
      from public.transmission_batches b
      where b.company_id = v_company
        and v_ident ~ '^[0-9]+$'
        and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
        and substring(b.number from '[0-9]+$')::bigint = v_ident::bigint
      order by b.created_at desc
      limit 1;
    end if;
  end if;

  insert into public.return_files
    (company_id, kind, reference, filename, content, sha256, batch_id)
  values (v_company, p_kind, coalesce(p_reference, ''), p_filename, p_content, v_sha, v_batch)
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.import_return_file(text, text, public.return_file_kind, text) is
  'Enregistre un fichier retour relevé dans la boîte aux lettres. Idempotent par empreinte, rattaché au lot par l''identification de fichier du type 000 (positions 50-55).';

revoke all on function public.import_return_file(text, text, public.return_file_kind, text) from public, anon;
grant execute on function public.import_return_file(text, text, public.return_file_kind, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. LA PRISE EN COMPTE
--
-- « Fournir la copie écran montrant la récupération de ce message ET SON
--   INTÉGRATION dans le logiciel. » L'intégration, c'est l'instant où un
--   utilisateur a vu le message et l'a traité. On l'horodate.
-- ---------------------------------------------------------------------------
create or replace function public.acknowledge_return_file(p_return_file_id uuid)
returns public.return_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_row     public.return_files;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  update public.return_files r
     set acknowledged_at = coalesce(r.acknowledged_at, now())
   where r.id = p_return_file_id and r.company_id = v_company
  returning * into v_row;

  if not found then
    raise exception 'return file not found'
      using errcode = 'P0002', hint = 'return_file_not_found';
  end if;
  return v_row;
end
$$;

revoke all on function public.acknowledge_return_file(uuid) from public, anon;
grant execute on function public.acknowledge_return_file(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. LE CONTRÔLE AVANT DÉPÔT
--
-- « S'assurer que les flux B2 ont reçu un RSP de paiement avant le dépôt de la
--   demande de conformité (le délai de réception est de 48 h après émission —
--   jours ouvrés). »
--
-- Cette fonction répond à la seule question qui compte au moment du dépôt :
-- quels lots envoyés n'ont pas encore de RSP, et depuis combien de temps.
-- ---------------------------------------------------------------------------
create or replace function public.batches_awaiting_return()
returns table (
  batch_id     uuid,
  batch_number text,
  sent_at      timestamptz,
  hours_since  numeric,
  has_service_message boolean
)
language sql
stable
security invoker
set search_path = ''
as $$
  select b.id, b.number, b.sent_at,
         round(extract(epoch from (now() - b.sent_at)) / 3600.0, 1),
         exists (select 1 from public.return_files f
                 where f.batch_id = b.id and f.kind = 'message_service')
  from public.transmission_batches b
  where b.company_id = app.current_company_id()
    and b.sent_at is not null
    and not exists (
      select 1 from public.return_files f
      where f.batch_id = b.id and f.kind = 'rsp'
    )
  order by b.sent_at;
$$;

comment on function public.batches_awaiting_return() is
  'Lots transmis dont aucun RSP n''est revenu. Le volet technique interdit de déposer la demande de conformité tant que cette liste n''est pas vide ; un message de service explique généralement pourquoi.';

revoke all on function public.batches_awaiting_return() from public, anon;
grant execute on function public.batches_awaiting_return() to authenticated, service_role;
