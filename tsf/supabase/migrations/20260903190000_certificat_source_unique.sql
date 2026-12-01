-- =============================================================================
-- 20260903190000_certificat_source_unique
-- Un seul endroit où lire le certificat, et une seule fonction pour le choisir.
-- Rollback : supabase/rollback/20260903190000_certificat_source_unique.sql
--
-- CE QUE CETTE MIGRATION SUPPRIME
--
-- Deux lectures d'un même fait. Le transport lisait
-- `CHIFFREMENT_CERTIFICAT_DESTINATAIRE` ; l'écran d'état interrogeait
-- `gie_certificates`. Renseigner l'une sans l'autre faisait fonctionner l'envoi
-- tout en affichant « magasin vide », ou l'inverse — et c'est toujours celle
-- qu'on ne regarde pas qui part sur le réseau.
--
-- Désormais la table fait autorité, et `app.certificat_chiffrement_actif()` est
-- le seul chemin pour y accéder. Le transport et l'écran appellent LA MÊME
-- fonction : la divergence n'est plus surveillée, elle est impossible.
--
-- SUR LA COLONNE `revoked`, ET POURQUOI JE REVIENS SUR MA PROPOSITION
--
-- Je la présentais comme un simple cache de la liste de révocation, donc comme
-- une seconde source à supprimer. Vérification faite, c'est inexact.
--
-- ETS-DT-001 § 6.2.2 décrit un second chemin : sur réception d'un message de
-- service « 4000 (certificat révoqué) », « le certificat peut être directement
-- récupéré du message de service reçu ». Nous pouvons donc apprendre une
-- révocation que la liste courante ne nomme pas encore. Ce n'est pas une copie
-- d'un fait connu ailleurs : c'est un fait distinct, et le perdre serait perdre
-- de la traçabilité.
--
-- La colonne disparaît quand même, mais pour une autre raison : la marquer
-- supposerait de MODIFIER une ligne de certificat, ce que votre exigence
-- d'immuabilité interdit. Le fait rejoint donc sa propre table, en append
-- seulement, avec sa source et sa date — plus de traçabilité qu'avant, pas
-- moins.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Les autorités rejoignent le magasin.
--
-- `CHIFFREMENT_AUTORITES` disparaît aussi : VALID-PTV-001 § 5.3 fait installer
-- « les certificats de l'AC Racine et de l'AC FACTURATION-TEST », qui sont des
-- certificats comme les autres et n'avaient aucune raison de vivre ailleurs.
-- ---------------------------------------------------------------------------
alter table public.gie_certificates
  add column if not exists role text not null default 'destinataire';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'gie_certificates_role') then
    alter table public.gie_certificates
      add constraint gie_certificates_role
      check (role in ('destinataire', 'autorite'));
  end if;
end
$$;

-- Une autorité n'a pas de boîte aux lettres : la contrainte doit s'en accommoder.
alter table public.gie_certificates
  drop constraint if exists gie_certificates_bal_check;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'gie_certificates_bal_selon_role') then
    alter table public.gie_certificates
      add constraint gie_certificates_bal_selon_role
      check (role = 'autorite' or btrim(bal) <> '');
  end if;
end
$$;

comment on column public.gie_certificates.role is
  'destinataire : le certificat vers lequel on chiffre. autorite : l''AC Racine ou l''AC FACTURATION, installées au préalable (VALID-PTV-001 § 5.3).';

-- ---------------------------------------------------------------------------
-- L'HORODATAGE DOIT DISTINGUER DEUX DÉPÔTS D'UNE MÊME TRANSACTION.
--
-- `now()` rend l'instant de DÉBUT de transaction : deux certificats chargés
-- coup sur coup le porteraient à l'identique, et « le plus récemment obtenu »
-- n'aurait plus de sens. `clock_timestamp()` avance, lui — c'est le même
-- correctif que pour la réception des retours.
-- ---------------------------------------------------------------------------
alter table public.gie_certificates
  alter column fetched_at set default clock_timestamp(),
  alter column created_at set default clock_timestamp();
alter table public.gie_revocation_lists
  alter column fetched_at set default clock_timestamp(),
  alter column created_at set default clock_timestamp();

-- ---------------------------------------------------------------------------
-- Un certificat est un fait : il s'insère, il ne se corrige pas.
--
-- La rotation crée une ligne NEUVE ; l'ancienne demeure avec son `fetched_at`,
-- de sorte que le dossier puisse montrer quel certificat couvrait quelle
-- période. C'est le même principe que pour le fichier émis et le journal des
-- tentatives.
-- ---------------------------------------------------------------------------
create or replace function app.forbid_certificate_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'a stored certificate cannot be deleted'
      using errcode = '23514', hint = 'certificate_indestructible';
  end if;
  raise exception 'a stored certificate is immutable: a rotation inserts a new row'
    using errcode = '23514', hint = 'certificate_immutable';
end
$$;

drop trigger if exists gie_certificates_immutable on public.gie_certificates;
create trigger gie_certificates_immutable
  before update or delete on public.gie_certificates
  for each row execute function app.forbid_certificate_mutation();

-- ---------------------------------------------------------------------------
-- La révocation apprise HORS de la liste.
--
-- Table à part, en append seulement, plutôt qu'un drapeau que l'on retournerait
-- sur la ligne du certificat. Elle porte la source, ce qui distingue une
-- révocation lue dans un message de service d'une révocation supposée.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_certificate_revocations (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null default app.current_company_id()
                      references public.companies (id) on delete restrict,
  certificate_id uuid not null references public.gie_certificates (id) on delete restrict,
  -- « message_service » quand un 4000 nous l'a appris (ETS-DT-001 § 6.2.2),
  -- « manuelle » quand un exploitant l'a constatée autrement.
  source         text not null check (source in ('message_service', 'manuelle')),
  reference      text not null default '',
  constatee_le   timestamptz not null default clock_timestamp(),
  created_at     timestamptz not null default clock_timestamp(),
  unique (certificate_id, source, reference)
);

alter table public.gie_certificate_revocations enable row level security;
revoke all on public.gie_certificate_revocations from public, anon, authenticated;
grant select on public.gie_certificate_revocations to authenticated;
grant all on public.gie_certificate_revocations to service_role;

drop policy if exists gie_certificate_revocations_select_own on public.gie_certificate_revocations;
create policy gie_certificate_revocations_select_own on public.gie_certificate_revocations
  for select to authenticated using (company_id = app.current_company_id());

drop trigger if exists gie_certificate_revocations_frozen on public.gie_certificate_revocations;
create trigger gie_certificate_revocations_frozen
  before update or delete on public.gie_certificate_revocations
  for each row execute function app.forbid_certificate_mutation();

comment on table public.gie_certificate_revocations is
  'Révocations apprises AUTREMENT que par la liste : ETS-DT-001 § 6.2.2 fait porter le nouveau certificat par le message de service 4000, qui peut donc nous l''apprendre avant que la liste ne le nomme. Fait distinct, pas copie.';

-- La colonne devient sans objet : elle supposait de modifier une ligne que le
-- déclencheur ci-dessus rend immuable.
alter table public.gie_certificates drop column if exists revoked;

-- ---------------------------------------------------------------------------
-- Les listes de révocation portent les numéros qu'elles révoquent.
--
-- SQL ne sait pas lire du DER. L'analyse se fait donc là où elle est déjà
-- écrite et éprouvée — `lireListeRevocation()` — et le résultat est déposé ici.
-- ---------------------------------------------------------------------------
alter table public.gie_revocation_lists
  add column if not exists serials text[] not null default '{}'::text[];

comment on column public.gie_revocation_lists.serials is
  'Numéros de série révoqués, en hexadécimal majuscule, extraits de la liste par le lecteur DER. Le DER complet reste conservé à côté : c''est lui qui fait foi.';

drop trigger if exists gie_revocation_lists_frozen on public.gie_revocation_lists;
create trigger gie_revocation_lists_frozen
  before update or delete on public.gie_revocation_lists
  for each row execute function app.forbid_certificate_mutation();

-- ---------------------------------------------------------------------------
-- LA FONCTION DE SÉLECTION — le cœur de cette migration.
--
-- Elle rend TOUJOURS une ligne, jamais une exception : `retenu` dit si un
-- certificat est utilisable, `motif` dit pourquoi quand il ne l'est pas. La
-- distinction compte en exploitation — « aucun certificat pour cette adresse »
-- et « un certificat existe mais il est révoqué » ne se corrigent pas de la
-- même façon.
--
-- Le DER sort en base 64 : il traverse du JSON pour atteindre la fonction Edge,
-- et l'hexadécimal de PostgreSQL y serait deux fois plus lourd.
-- ---------------------------------------------------------------------------
create or replace function app.certificat_chiffrement_actif(p_adresse text)
returns table (
  certificate_id   uuid,
  der_base64       text,
  fingerprint      text,
  serial           text,
  subject_dn       text,
  bal              text,
  not_before       timestamptz,
  not_after        timestamptz,
  autorites_base64 text[],
  crl_id           uuid,
  crl_base64       text,
  crl_this_update  timestamptz,
  crl_next_update  timestamptz,
  revocation_source text,
  retenu           boolean,
  motif            text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company     public.companies;
  v_env         text;
  v_cert        public.gie_certificates;
  v_crl         public.gie_revocation_lists;
  v_hors_liste  public.gie_certificate_revocations;
  v_candidats   integer;
  v_autorites   text[];
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  -- L'environnement suit le mode de la société : la recette ne doit jamais
  -- chiffrer avec un certificat de production, ni l'inverse.
  v_env := case when v_company.b2_test_mode then 'VALIDATION' else 'PRODUCTION' end;

  select array_agg(encode(a.der, 'base64') order by a.fetched_at)
    into v_autorites
  from public.gie_certificates a
  where a.company_id = v_company.id and a.environment = v_env
    and a.role = 'autorite' and a.der is not null;

  select l.* into v_crl
  from public.gie_revocation_lists l
  where l.company_id = v_company.id and l.environment = v_env
  order by l.this_update desc nulls last, l.fetched_at desc, l.created_at desc
  limit 1;

  select count(*) into v_candidats
  from public.gie_certificates c
  where c.company_id = v_company.id and c.environment = v_env
    and c.role = 'destinataire' and c.bal = p_adresse;

  -- Le plus récemment obtenu parmi ceux qui sont valides aujourd'hui.
  select c.* into v_cert
  from public.gie_certificates c
  where c.company_id = v_company.id and c.environment = v_env
    and c.role = 'destinataire' and c.bal = p_adresse
    and (c.not_before is null or c.not_before <= now())
    and (c.not_after  is null or c.not_after  >= now())
  order by c.fetched_at desc, c.created_at desc
  limit 1;

  if v_cert.id is not null then
    select r.* into v_hors_liste
    from public.gie_certificate_revocations r
    where r.certificate_id = v_cert.id
    order by r.constatee_le desc
    limit 1;
  end if;

  return query select
    v_cert.id,
    case when v_cert.der is null then null else encode(v_cert.der, 'base64') end,
    coalesce(v_cert.fingerprint, ''),
    coalesce(v_cert.serial, ''),
    coalesce(v_cert.subject_dn, ''),
    coalesce(v_cert.bal, p_adresse),
    v_cert.not_before,
    v_cert.not_after,
    coalesce(v_autorites, array[]::text[]),
    v_crl.id,
    case when v_crl.der is null then null else encode(v_crl.der, 'base64') end,
    v_crl.this_update,
    v_crl.next_update,
    -- Par quoi la révocation a été jugée. C'est cette information que le journal
    -- conserve : savoir qu'un certificat n'était pas révoqué ne vaut que si
    -- l'on sait sur quoi ce verdict reposait.
    case
      when v_hors_liste.id is not null then
        format('message de service (%s, constaté le %s)',
               coalesce(nullif(v_hors_liste.reference, ''), 'sans référence'),
               to_char(v_hors_liste.constatee_le, 'YYYY-MM-DD'))
      when v_crl.id is not null then
        format('liste de révocation du %s (%s numéro(s), prochaine le %s)',
               to_char(v_crl.this_update, 'YYYY-MM-DD'),
               cardinality(v_crl.serials),
               coalesce(to_char(v_crl.next_update, 'YYYY-MM-DD'), 'non précisée'))
      else 'aucune source de révocation'
    end,
    -- Retenu ?
    v_cert.id is not null
      and v_crl.id is not null
      and not (v_cert.serial = any (v_crl.serials))
      and v_hors_liste.id is null
      and (v_crl.next_update is null or v_crl.next_update >= now())
      and coalesce(cardinality(v_autorites), 0) > 0,
    -- Motif
    case
      when v_candidats = 0 then
        format('Aucun certificat de destinataire n''est enregistré pour « %s » en environnement %s.',
               p_adresse, v_env)
      when v_cert.id is null then
        format('%s certificat(s) enregistré(s) pour « %s », aucun valide aujourd''hui.',
               v_candidats, p_adresse)
      when coalesce(cardinality(v_autorites), 0) = 0 then
        'Aucun certificat d''autorité n''est installé : la chaîne de confiance ne peut pas être établie (VALID-PTV-001 § 5.3).'
      when v_hors_liste.id is not null then
        format('Certificat révoqué, appris hors liste le %s.',
               to_char(v_hors_liste.constatee_le, 'YYYY-MM-DD'))
      when v_crl.id is null then
        'Aucune liste de révocation n''a été téléchargée : impossible d''établir que ce certificat n''est pas révoqué. Refuser est le choix prudent, à confirmer auprès du GIE.'
      when v_cert.serial = any (v_crl.serials) then
        format('Le certificat %s figure dans la liste de révocation du %s.',
               v_cert.serial, to_char(v_crl.this_update, 'YYYY-MM-DD'))
      when v_crl.next_update is not null and v_crl.next_update < now() then
        format('La liste de révocation a expiré le %s : elle n''établit plus rien.',
               to_char(v_crl.next_update, 'YYYY-MM-DD'))
      else
        format('Certificat %s, valide jusqu''au %s.',
               v_cert.serial, to_char(v_cert.not_after, 'YYYY-MM-DD'))
    end;
end
$$;

comment on function app.certificat_chiffrement_actif(text) is
  'LE seul chemin pour obtenir un certificat de chiffrement. Le transport et l''écran d''état l''appellent tous deux : ce qui est affiché est, par construction, ce qui chiffrera. Rend toujours une ligne — `retenu` et `motif` — jamais une exception.';

grant execute on function app.certificat_chiffrement_actif(text) to authenticated, service_role;

-- Le transport y accède par une fonction publique, comme au reste.
create or replace function public.certificat_de_chiffrement(p_adresse text)
returns table (
  certificate_id   uuid,
  der_base64       text,
  fingerprint      text,
  serial           text,
  subject_dn       text,
  bal              text,
  not_before       timestamptz,
  not_after        timestamptz,
  autorites_base64 text[],
  crl_id           uuid,
  crl_base64       text,
  crl_this_update  timestamptz,
  crl_next_update  timestamptz,
  revocation_source text,
  retenu           boolean,
  motif            text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select * from app.certificat_chiffrement_actif(p_adresse);
$$;

comment on function public.certificat_de_chiffrement(text) is
  'Point d''entrée du transport vers app.certificat_chiffrement_actif(). Une enveloppe, pas une seconde règle.';

revoke all on function public.certificat_de_chiffrement(text) from public, anon;
grant execute on function public.certificat_de_chiffrement(text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Les chargeurs.
--
-- L'analyse du DER se fait en TypeScript, où elle est déjà écrite et éprouvée.
-- Ces fonctions reçoivent le résultat : SQL ne lit pas de l'ASN.1, et prétendre
-- le contraire mènerait à une seconde implémentation.
-- ---------------------------------------------------------------------------
create or replace function public.import_gie_certificate(
  p_role        text,
  p_environment text,
  p_bal         text,
  p_subject_dn  text,
  p_serial      text,
  p_fingerprint text,
  p_not_before  timestamptz,
  p_not_after   timestamptz,
  p_der_base64  text
)
returns public.gie_certificates
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.gie_certificates;
begin
  select * into v_row from public.gie_certificates c
  where c.company_id = app.current_company_id()
    and c.environment = p_environment
    and c.bal = coalesce(p_bal, '')
    and c.fingerprint = p_fingerprint;
  if found then
    -- Charger deux fois le même certificat n'en crée pas un second : la
    -- fonction est idempotente par empreinte, comme l'import des retours l'est
    -- par contenu.
    return v_row;
  end if;

  insert into public.gie_certificates
    (environment, bal, subject_dn, serial, fingerprint, not_before, not_after, der, role)
  values (p_environment, coalesce(p_bal, ''), p_subject_dn, p_serial, p_fingerprint,
          p_not_before, p_not_after, decode(p_der_base64, 'base64'), p_role)
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.import_gie_certificate(text, text, text, text, text, text, timestamptz, timestamptz, text) is
  'Dépose un certificat au magasin. Idempotente par empreinte. Une rotation appelle cette fonction : elle insère une ligne neuve, l''ancienne demeure.';

revoke all on function public.import_gie_certificate(text, text, text, text, text, text, timestamptz, timestamptz, text) from public, anon;
grant execute on function public.import_gie_certificate(text, text, text, text, text, text, timestamptz, timestamptz, text) to authenticated, service_role;

create or replace function public.import_gie_revocation_list(
  p_environment text,
  p_issuer_dn   text,
  p_this_update timestamptz,
  p_next_update timestamptz,
  p_serials     text[],
  p_der_base64  text
)
returns public.gie_revocation_lists
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.gie_revocation_lists;
begin
  select * into v_row from public.gie_revocation_lists l
  where l.company_id = app.current_company_id()
    and l.environment = p_environment
    and l.this_update is not distinct from p_this_update;
  if found then
    return v_row;
  end if;

  insert into public.gie_revocation_lists
    (environment, issuer_dn, this_update, next_update, entry_count, serials, der)
  values (p_environment, p_issuer_dn, p_this_update, p_next_update,
          coalesce(cardinality(p_serials), 0), coalesce(p_serials, '{}'::text[]),
          decode(p_der_base64, 'base64'))
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.import_gie_revocation_list(text, text, timestamptz, timestamptz, text[], text) is
  'Dépose une liste de révocation. Idempotente par date d''émission. Une liste plus récente s''ajoute, elle ne remplace pas.';

revoke all on function public.import_gie_revocation_list(text, text, timestamptz, timestamptz, text[], text) from public, anon;
grant execute on function public.import_gie_revocation_list(text, text, timestamptz, timestamptz, text[], text) to authenticated, service_role;

create or replace function public.revoquer_certificat_hors_liste(
  p_certificate_id uuid,
  p_source         text,
  p_reference      text default ''
)
returns public.gie_certificate_revocations
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.gie_certificate_revocations;
begin
  insert into public.gie_certificate_revocations
    (certificate_id, source, reference)
  values (p_certificate_id, p_source, coalesce(p_reference, ''))
  on conflict (certificate_id, source, reference) do nothing
  returning * into v_row;

  if v_row.id is null then
    select * into v_row from public.gie_certificate_revocations r
    where r.certificate_id = p_certificate_id and r.source = p_source
      and r.reference = coalesce(p_reference, '');
  end if;

  return v_row;
end
$$;

comment on function public.revoquer_certificat_hors_liste(uuid, text, text) is
  'Consigne une révocation apprise autrement que par la liste — un message de service 4000, typiquement (ETS-DT-001 § 6.2.2). Le certificat lui-même n''est pas modifié.';

revoke all on function public.revoquer_certificat_hors_liste(uuid, text, text) from public, anon;
grant execute on function public.revoquer_certificat_hors_liste(uuid, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- LE JOURNAL CONSERVE CE SUR QUOI LE CHIFFREMENT A REPOSÉ.
--
-- `TraceChiffrement` calculait déjà le numéro de série du certificat employé,
-- et le jetait. Sans persistance, la vérification s'arrête au laboratoire :
-- rien ne permet, sur un envoi réel, de rapprocher le certificat affiché de
-- celui qui a servi.
--
-- Cinq valeurs, qui ne se recalculent pas après coup — le certificat peut avoir
-- tourné, la liste avoir été remplacée : l'empreinte, le numéro de série, la
-- boîte destinataire, le verdict de validation, et la source sur laquelle la
-- révocation a été jugée.
-- ---------------------------------------------------------------------------
alter table public.transmissions
  add column if not exists certificate_fingerprint text not null default '',
  add column if not exists certificate_serial      text not null default '',
  add column if not exists recipient_bal           text not null default '',
  add column if not exists certificate_validation  text not null default '',
  add column if not exists revocation_source       text not null default '';

comment on column public.transmissions.certificate_validation is
  'Verdict des six vérifications d''ETS-DT-001 § 6.2.4 au moment de cet envoi. « conforme », ou la liste des contrôles tombés.';
comment on column public.transmissions.revocation_source is
  'Ce sur quoi la révocation a été jugée : la liste de révocation employée, avec sa date, ou le message de service qui l''a apprise. Savoir qu''un certificat n''était pas révoqué ne vaut que si l''on sait sur quoi ce verdict reposait.';

create index if not exists transmissions_certificate_fingerprint_idx
  on public.transmissions (company_id, certificate_fingerprint)
  where certificate_fingerprint <> '';

-- L'ancienne signature disparaît : conservée, elle rendrait ambigu tout appel
-- qui s'arrête avant les paramètres de certificat.
drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status,
  text, text, text, text, text, text, jsonb);

create or replace function public.record_transmission_attempt(
  p_batch_id          uuid,
  p_transport         public.transmission_transport,
  p_status            public.transmission_attempt_status,
  p_remote_message_id text default '',
  p_error_code        text default '',
  p_error_message     text default '',
  p_idempotency_key   text default '',
  p_smtp_subject      text default '',
  p_smtp_message_id   text default '',
  p_smtp_headers      jsonb default '{}'::jsonb,
  -- Ce sur quoi le chiffrement a reposé, au moment de cet envoi. Ces cinq
  -- valeurs ne se recalculent pas après coup : le certificat peut avoir tourné,
  -- la liste de révocation avoir été remplacée.
  p_certificate_fingerprint text default '',
  p_certificate_serial      text default '',
  p_recipient_bal           text default '',
  p_certificate_validation  text default '',
  p_revocation_source       text default ''
)
returns public.transmissions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_file     public.transmission_files;
  v_blocking integer;
  v_next     integer;
  v_key      text := btrim(coalesce(p_idempotency_key, ''));
  v_subject  text := btrim(coalesce(p_smtp_subject, ''));
  v_compost  text := '';
  v_row      public.transmissions;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  -- Le fichier de ce lot, qu'il en soit l'ancre ou l'un des lots portés. Sur un
  -- fichier groupé, seul le premier lot figure dans `transmission_files.batch_id` ;
  -- chercher par lui seul ferait croire qu'aucun fichier n'a été produit pour
  -- les autres.
  select f.* into v_file
  from public.transmission_files f
  join public.transmission_file_batches fb on fb.file_id = f.id
  where fb.batch_id = p_batch_id and fb.company_id = v_company;
  if not found then
    select f.* into v_file
    from public.transmission_files f
    join public.transmission_batches b on b.id = f.batch_id
    where f.batch_id = p_batch_id and b.company_id = v_company;
  end if;
  if v_file.id is null then
    raise exception 'no B2 file has been produced for this batch'
      using errcode = 'P0002', hint = 'b2_file_missing';
  end if;

  -- IDEMPOTENCE : le même appel rejoué rend la même tentative, sans en créer
  -- une seconde. C'est ce qui rend un worker sûr après une coupure.
  if v_key <> '' then
    select * into v_row from public.transmissions t
    where t.batch_id = p_batch_id and t.idempotency_key = v_key;
    if found then
      return v_row;
    end if;
  end if;

  -- Le sujet, quand il est fourni, doit suivre le profil « autres PS ».
  if v_subject <> '' then
    if v_subject !~ '^IR/[0-9]+/[0-9]{19}/[0-9]{5}$' then
      raise exception 'the SMTP subject does not follow the « autres PS » profile: %', v_subject
        using errcode = '22023', hint = 'smtp_subject_malformed';
    end if;
    v_compost := split_part(v_subject, '/', 3);
  end if;

  if p_status = 'accepte' then
    -- ANTI-DOUBLON : le Frontal ne doit pas recevoir deux fois le même lot, et
    -- son rang ne peut pas resservir avant 160 jours. Une reprise passe par
    -- `repackage_batch()`, qui fabrique un lot neuf.
    if exists (
      select 1 from public.transmissions t
      where t.batch_id = p_batch_id
        and t.status = 'accepte'
        and t.content_sha256 = v_file.sha256
    ) then
      raise exception 'this file has already been transmitted'
        using errcode = '23505', hint = 'already_transmitted';
    end if;

    select count(*) into v_blocking
    from public.b2_file_preflight(p_batch_id) where severity = 'error';
    if v_blocking > 0 then
      raise exception 'the B2 file does not pass its preflight checks'
        using errcode = '23514', hint = 'preflight_failed';
    end if;

    -- Un envoi réel accepté sans sujet mémorisé serait un envoi dont aucun
    -- retour ne se rattacherait. L'export manuel et le simulateur en sont
    -- dispensés : le premier ne construit pas de message SMTP, le second
    -- n'éprouve que le cycle.
    if p_transport = 'smtp_cnda' and v_subject = '' then
      raise exception 'a real transmission must carry its SMTP subject'
        using errcode = '23514', hint = 'smtp_subject_required';
    end if;

    -- ETS-DT-001 § 4.1.6.1 : « L'identifiant du logiciel de chiffrement doit
    -- figurer dans l'en-tête SMTP ». Il est attribué par le GIE à l'issue des
    -- tests (§ 6.3.1.1). Tant qu'il ne l'est pas, un envoi réel partirait sans
    -- lui — et rien n'empêcherait qu'une valeur plausible soit saisie un soir
    -- de campagne pour « débloquer » un test, puis parte en production.
    if p_transport = 'smtp_cnda'
       and (select c.gie_encryption_software_id from public.companies c
            where c.id = v_company) = '' then
      raise exception 'the GIE encryption software identifier has not been assigned yet'
        using errcode = '23514', hint = 'encryption_id_unassigned';
    end if;
  end if;

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, error_code, error_message, idempotency_key, retryable,
    compostage, smtp_subject, smtp_message_id, smtp_headers,
    certificate_fingerprint, certificate_serial, recipient_bal,
    certificate_validation, revocation_source,
    completed_at
  )
  values (
    v_company, p_batch_id, p_transport, v_next, p_status, v_file.sha256,
    coalesce(p_remote_message_id, ''), coalesce(p_error_code, ''),
    coalesce(p_error_message, ''), v_key,
    p_status <> 'accepte' and exists (
      select 1 from public.transmission_retryable_errors e
      where e.error_code = coalesce(p_error_code, '')),
    v_compost, v_subject, coalesce(p_smtp_message_id, ''),
    coalesce(p_smtp_headers, '{}'::jsonb),
    coalesce(p_certificate_fingerprint, ''), coalesce(p_certificate_serial, ''),
    coalesce(p_recipient_bal, ''), coalesce(p_certificate_validation, ''),
    coalesce(p_revocation_source, ''),
    now()
  )
  returning * into v_row;

  -- Le lot suit sa tentative : une remise acceptée le fait passer à « envoyé ».
  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb, text, text, text, text, text) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb, text, text, text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- L'ÉCRAN D'ÉTAT APPELLE LA MÊME FONCTION QUE LE TRANSPORT.
--
-- Il comptait les lignes du magasin ; il demande maintenant le certificat
-- retenu, et affiche son empreinte et son numéro de série. Ce qu'il montre est,
-- par construction, ce qui chiffrera.
-- ---------------------------------------------------------------------------
create or replace function public.gie_campaign_readiness()
returns table (
  requirement text,
  ready       boolean,
  detail      text,
  unblocked_by text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company public.companies;
  v_cert    record;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  return query
  select 'Identifiant du logiciel de chiffrement',
         v_company.gie_encryption_software_id <> '',
         case when v_company.gie_encryption_software_id <> ''
              then format('Attribué : « %s ». Il est porté en en-tête X-SV_CHIFFREMENT.',
                          v_company.gie_encryption_software_id)
              else 'Non attribué. Aucun envoi réel ne part tant qu''il le reste.'
         end,
         'GIE SESAM-Vitale, étape 5 de la procédure ETS-DT-001 § 6.3.1.1.';

  return query
  select 'Points d''accès à l''annuaire IGC OSI',
         (select count(*) from public.gie_directory_endpoints) = 4,
         format('%s point(s) d''accès renseigné(s), cités des documents.',
                (select count(*) from public.gie_directory_endpoints)),
         'Acquis : ETS-DT-001 § 6.2.2-6.2.3 et VALID-PTV-001 § 5.5-5.6.';

  -- LA MÊME FONCTION QUE LE TRANSPORT.
  --
  -- Pas une requête équivalente, pas un filtre recopié : le même appel. C'est
  -- ce qui rend impossible d'afficher un certificat autre que celui qui
  -- chiffrera. La boîte interrogée est celle que l'acheminement désigne.
  select * into v_cert
  from app.certificat_chiffrement_actif(
    (select substring(app.b2_company_recipient_number(v_company) from 7 for 2)
         || substring(app.b2_company_recipient_number(v_company) from 12 for 3)
         || '@'
         || substring(app.b2_company_recipient_number(v_company) from 12 for 3)
         || '.'
         || substring(app.b2_company_recipient_number(v_company) from 7 for 2)
         || '.'
         || coalesce(nullif(btrim(coalesce(v_company.b2_settings ->> 'domaine_rsv', '')), ''),
                     'rss.fr')));

  return query
  select 'Certificat de chiffrement de l''AM',
         v_cert.retenu,
         case when v_cert.certificate_id is not null
              then format('Empreinte %s, série %s. %s',
                          v_cert.fingerprint, v_cert.serial, v_cert.motif)
              else v_cert.motif
         end,
         'Accès au Réseau SESAM-Vitale, puis téléchargement LDAP (VALID-PTV-001 § 5.5).';

  return query
  select 'Liste de révocation',
         v_cert.crl_id is not null,
         v_cert.revocation_source,
         'Accès au Réseau SESAM-Vitale, puis téléchargement LDAP (VALID-PTV-001 § 5.6).';

  return query
  select 'Certificats révoqués de test',
         false,
         'Non fournis. Les tests 2 et 4 du § 6.9.1 exigent « les certificats fournis avec le plan de tests par le GIE SESAM-Vitale », et le flux doit partir sur la boîte 02997.',
         'GIE SESAM-Vitale, avec le plan de tests.';

  return query
  select 'Vérifications du certificat (§ 6.2.4)',
         (select count(*) = 0 from public.certificate_check_rules where not implemented),
         format('%s vérification(s) sur %s implémentée(s).',
                (select count(*) from public.certificate_check_rules where implemented),
                (select count(*) from public.certificate_check_rules)),
         'Module de chiffrement, éprouvable seulement avec les certificats de test.';

  return query
  select 'Module de chiffrement de transport',
         false,
         'Absent. AES-128-CBC, clé de session sous RSA 2048, objet CMS non signé selon la RFC 5751 (ETS-DT-001 § 6.2.1).',
         'À écrire. Ne dépend d''aucun élément du GIE pour être écrit, seulement pour être éprouvé.';

  return query
  select 'Compression GZIP',
         false,
         'Absente. RFC 1952, ZLIB 1.1.3 ou supérieure, fichier limité à 7 Mo (ETS-DT-001 RG_EM120).',
         'À écrire. Ne dépend d''aucun élément du GIE.';

  return query
  select 'Paramètres réseau du RSV',
         false,
         'Serveur SMTP, port, identifiants et boîte de retour non communiqués. La configuration refuse de démarrer sur une valeur manquante plutôt que d''en inventer une.',
         'GIE SESAM-Vitale, à l''ouverture de l''accès.';
end
$$;
