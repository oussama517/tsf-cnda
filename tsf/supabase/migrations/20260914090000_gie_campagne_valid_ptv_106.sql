-- =============================================================================
-- 20260914090000_gie_campagne_valid_ptv_106
-- La campagne GIE VALID-PTV-001 v1.06, catégorie « Autres PS » : son
-- référentiel, sa trace, ses contrôles, et la reconnaissance des 4000.
-- Rollback : supabase/rollback/20260914090000_gie_campagne_valid_ptv_106.sql
--
-- LE DOCUMENT DE RÉFÉRENCE
--
-- VALID-PTV-001 v1.06, transmis par le service Validation du GIE. TSF relève
-- des « Autres PS » (§ 1 : « les transporteurs — transporteurs sanitaires et
-- sociétés de taxis conventionnés ») : chapitres 5 (annuaire OSI) et 6.9
-- (flux Autres PS), plus § 6.4 (zone message) et § 6.5 (identifiant du
-- logiciel de chiffrement). ETS-DT-001 v01.52.00 reste la référence des formats
-- de message, notamment pour les messages de service (§ 5.2.2, annexe A3-2).
--
-- CE QUE CE LOT NE TOUCHE PAS
--
-- Le moteur B2 : ni `b2_flow`, ni le sérialiseur, ni les lots, ni le Type
-- 000/999, ni le routage, ni les statuts. La zone message « TSF - HK INVEST »
-- que la campagne exige s'obtient par un PROFIL DE SOCIÉTÉ dédié — les colonnes
-- existantes `b2_software_name` et `b2_publisher_name` d'une société de
-- campagne —, et non en changeant `app.b2_zone_message()` : la société CNDA
-- garde « TSF 1.0 - HK INVEST », que son volet technique exige.
--
-- RIEN N'EST INVENTÉ
--
-- Les BAL et numéros destinataires viennent du § 3.1, les DN de l'annuaire des
-- § 5.5 et 5.6, les tests et leurs critères du § 6.9. Le numéro émetteur, le
-- type destinataire, l'identifiant du logiciel de chiffrement et les
-- certificats révoqués de test viendront de l'interlocuteur Validation : ce lot
-- leur fait une place et refuse d'avancer sans eux.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. L'annuaire, aligné sur v1.06.
--
-- L'historique du document le dit : v1.06 = « Correction des requêtes LDAP
-- (Liste de révocation) ». Le § 5.6 écrit désormais `o=sesam-vitale` en
-- minuscules. La comparaison des DN est insensible à la casse pour cet
-- attribut, l'écart est donc sans effet ; on recopie tout de même le texte
-- exact, et la source cite la bonne version.
-- ---------------------------------------------------------------------------
update public.gie_directory_endpoints
   set dn_template = 'cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr',
       attribute   = 'certificateRevocationList',
       source      = 'VALID-PTV-001 v1.06 § 5.6'
 where id = 'validation_revocation';

update public.gie_directory_endpoints
   set dn_template = 'cn={bal},ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr',
       attribute   = 'userCertificate',
       source      = 'VALID-PTV-001 v1.06 § 5.5'
 where id = 'validation_certificat';

-- ---------------------------------------------------------------------------
-- 2. Les boîtes du frontal de Validation — § 3.1.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_vl_mailboxes (
  bal                 text primary key check (bal ~ '^[^@\s]+@[^@\s]+$'),
  famille             text not null check (famille in ('AMO', 'AMC')),
  numero_destinataire text not null check (numero_destinataire ~ '^[0-9]{14}$'),
  regime              text check (regime is null or regime ~ '^[0-9]{2}$'),
  caisse              text check (caisse is null or caisse ~ '^[0-9]{3}$'),
  source              text not null check (btrim(source) <> ''),
  constraint gie_vl_mailboxes_amo_routing
    check (famille <> 'AMO' or (regime is not null and caisse is not null))
);

alter table public.gie_vl_mailboxes enable row level security;
revoke all on public.gie_vl_mailboxes from public, anon, authenticated;
grant select on public.gie_vl_mailboxes to authenticated;
grant all on public.gie_vl_mailboxes to service_role;
drop policy if exists gie_vl_mailboxes_read on public.gie_vl_mailboxes;
create policy gie_vl_mailboxes_read on public.gie_vl_mailboxes
  for select to authenticated using (true);

insert into public.gie_vl_mailboxes (bal, famille, numero_destinataire, regime, caisse, source) values
  ('01996@996.01.rss.fr', 'AMO', '00000001000996', '01', '996', 'VALID-PTV-001 v1.06 § 3.1'),
  ('02997@997.02.rss.fr', 'AMO', '00000002000997', '02', '997', 'VALID-PTV-001 v1.06 § 3.1'),
  ('dre.1234567890.996.0@996.01.rss.fr', 'AMC', '12345678909960', null, null, 'VALID-PTV-001 v1.06 § 3.1')
on conflict (bal) do update set
  famille = excluded.famille, numero_destinataire = excluded.numero_destinataire,
  regime = excluded.regime, caisse = excluded.caisse, source = excluded.source;

comment on table public.gie_vl_mailboxes is
  'Les boîtes du frontal de test Validation et le numéro destinataire que chacune attend, VALID-PTV-001 v1.06 § 3.1. La boîte AMC ne concerne pas les Autres PS, dont les flux ne vont qu''aux AMO.';

-- ---------------------------------------------------------------------------
-- 3. Les paramètres de la campagne.
--
-- Des consignes, pas des réglages techniques. Chacune porte sa source.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_campaign_parameters (
  cle    text primary key,
  valeur text not null,
  source text not null check (btrim(source) <> '')
);

alter table public.gie_campaign_parameters enable row level security;
revoke all on public.gie_campaign_parameters from public, anon, authenticated;
grant select on public.gie_campaign_parameters to authenticated;
grant all on public.gie_campaign_parameters to service_role;
drop policy if exists gie_campaign_parameters_read on public.gie_campaign_parameters;
create policy gie_campaign_parameters_read on public.gie_campaign_parameters
  for select to authenticated using (true);

insert into public.gie_campaign_parameters (cle, valeur, source) values
  ('logiciel', 'TSF',
   'VALID-PTV-001 v1.06 § 6.4 : « [Logiciel] – [Raison sociale de votre société] » ; consigne HK INVEST : « TSF - HK INVEST »'),
  ('editeur', 'HK INVEST',
   'VALID-PTV-001 v1.06 § 6.4 ; consigne HK INVEST : « TSF - HK INVEST »'),
  ('tests_non_chiffres_demandes', 'non',
   'VALID-PTV-001 v1.06 § 6.9.2 : préparés seulement si l''interlocuteur Validation les demande')
on conflict (cle) do update set valeur = excluded.valeur, source = excluded.source;

comment on table public.gie_campaign_parameters is
  'Consignes de la campagne VALID-PTV-001 v1.06, chacune sourcée. La zone message attendue se déduit de « logiciel » et « editeur » par le même format que app.b2_zone_message().';

-- ---------------------------------------------------------------------------
-- 4. Les tests de la campagne, dans l'ordre d'exécution.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_campaign_tests (
  code               text primary key check (code ~ '^[A-Z0-9_]+$'),
  ordre              smallint not null unique,
  paragraphe         text not null,
  intitule           text not null,
  nature             text not null check (nature in ('annuaire', 'envoi')),
  bal_imposee        text references public.gie_vl_mailboxes (bal),
  compression        boolean,
  chiffrement        boolean,
  certificat_revoque boolean not null default false,
  conditionnel       boolean not null default false,
  critere_reussite   text not null check (btrim(critere_reussite) <> ''),
  source             text not null check (btrim(source) <> ''),
  constraint gie_campaign_tests_envoi_complet
    check (nature <> 'envoi' or (compression is not null and chiffrement is not null)),
  constraint gie_campaign_tests_revoque_chiffre
    check (not certificat_revoque or (chiffrement and bal_imposee is not null))
);

alter table public.gie_campaign_tests enable row level security;
revoke all on public.gie_campaign_tests from public, anon, authenticated;
grant select on public.gie_campaign_tests to authenticated;
grant all on public.gie_campaign_tests to service_role;
drop policy if exists gie_campaign_tests_read on public.gie_campaign_tests;
create policy gie_campaign_tests_read on public.gie_campaign_tests
  for select to authenticated using (true);

insert into public.gie_campaign_tests
  (code, ordre, paragraphe, intitule, nature, bal_imposee, compression, chiffrement,
   certificat_revoque, conditionnel, critere_reussite, source)
values
  ('ANNUAIRE_CERTIFICAT', 1, '§ 5.5', 'Acquisition d''un certificat',
   'annuaire', null, null, null, false, false,
   'Le certificat de la BAL est stocké ; il est signé par l''OSI, valide à la date du jour, non révoqué, et son sujet est conforme.',
   'VALID-PTV-001 v1.06 § 5.5'),
  ('ANNUAIRE_LCR', 2, '§ 5.6', 'Téléchargement de la liste de révocation',
   'annuaire', null, null, null, false, false,
   'La liste de révocation publiée par l''AC de test de l''OSI est téléchargée et installée.',
   'VALID-PTV-001 v1.06 § 5.6'),
  ('IDENTIFIANT_LOGICIEL', 3, '§ 6.5', 'Vérification du transport de l''identifiant du logiciel de chiffrement',
   'envoi', null, false, true, false, false,
   'Le flux chiffré porte l''en-tête X-SV_CHIFFREMENT ; l''interlocuteur Validation constate l''arrivée, l''acceptation et l''identifiant correct. Pour les Autres PS, l''acceptation tient lieu d''ARL (§ 6.2).',
   'VALID-PTV-001 v1.06 § 6.5 et § 6.2 ; ETS-DT-001 § 4.1.6.1'),
  ('AUTRES_PS_1', 4, '§ 6.9.1.1', 'Chiffrement d''un flux aller non compressé',
   'envoi', null, false, true, false, false,
   'Le frontal accepte le flux. Aucun ARL n''est attendu pour les Autres PS.',
   'VALID-PTV-001 v1.06 § 6.9.1.1'),
  ('AUTRES_PS_2', 5, '§ 6.9.1.2', 'Chiffrement d''un flux non compressé avec un certificat révoqué',
   'envoi', '02997@997.02.rss.fr', false, true, true, false,
   'Le frontal rejette le flux par un message de service 4000 « Erreur Chiffrement » ; le nouveau certificat est intégré ; la même facture, chiffrée avec lui, est acceptée.',
   'VALID-PTV-001 v1.06 § 6.9.1.2'),
  ('AUTRES_PS_3', 6, '§ 6.9.1.3', 'Chiffrement d''un flux aller compressé',
   'envoi', null, true, true, false, false,
   'Le frontal décompresse et accepte le flux.',
   'VALID-PTV-001 v1.06 § 6.9.1.3'),
  ('AUTRES_PS_4', 7, '§ 6.9.1.4', 'Chiffrement d''un flux aller compressé avec un certificat révoqué',
   'envoi', '02997@997.02.rss.fr', true, true, true, false,
   'Message de service 4000, intégration du nouveau certificat, puis acceptation de la même facture compressée et chiffrée.',
   'VALID-PTV-001 v1.06 § 6.9.1.4'),
  ('AUTRES_PS_NC_1', 8, '§ 6.9.2.1', 'Flux aller non compressé, non chiffré',
   'envoi', null, false, false, false, true,
   'Le frontal accepte le flux.',
   'VALID-PTV-001 v1.06 § 6.9.2.1'),
  ('AUTRES_PS_NC_2', 9, '§ 6.9.2.2', 'Flux aller compressé, non chiffré',
   'envoi', null, true, false, false, true,
   'Le frontal décompresse et accepte le flux.',
   'VALID-PTV-001 v1.06 § 6.9.2.2')
on conflict (code) do update set
  ordre = excluded.ordre, paragraphe = excluded.paragraphe, intitule = excluded.intitule,
  nature = excluded.nature, bal_imposee = excluded.bal_imposee,
  compression = excluded.compression, chiffrement = excluded.chiffrement,
  certificat_revoque = excluded.certificat_revoque, conditionnel = excluded.conditionnel,
  critere_reussite = excluded.critere_reussite, source = excluded.source;

comment on table public.gie_campaign_tests is
  'Les tests de VALID-PTV-001 v1.06 applicables aux Autres PS, dans l''ordre d''exécution. Les tests 2 et 4 exigent la BAL 02997 (« afin de valider ce test, il est nécessaire de transmettre le flux sur la BAL 02997@997.02.rss.fr »). Les tests non chiffrés du § 6.9.2 sont conditionnels.';

-- ---------------------------------------------------------------------------
-- 5. Les certificats révoqués imposés par le plan — § 6.9.1.2 et § 6.9.1.4.
--
-- « Les Certificats à utiliser sont ceux fournis avec le plan de tests par le
-- GIE SESAM-Vitale. » Ils ne vont PAS dans `gie_certificates` : le sélecteur
-- ordinaire les verrait, et un certificat révoqué que la liste ne nommerait pas
-- encore pourrait y être retenu pour un envoi ordinaire. Ici, ils ne servent
-- qu'aux deux tests qui les exigent, vers la seule BAL que ces tests désignent.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_campaign_imposed_certificates (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null default app.current_company_id()
               references public.companies (id) on delete cascade,
  test_code   text not null references public.gie_campaign_tests (code)
               check (test_code in ('AUTRES_PS_2', 'AUTRES_PS_4')),
  bal         text not null check (bal = '02997@997.02.rss.fr'),
  der         bytea not null,
  fingerprint text not null check (fingerprint ~ '^[0-9A-Fa-f:]{32,}$'),
  serial      text not null check (btrim(serial) <> ''),
  subject_dn  text not null default '',
  not_before  timestamptz,
  not_after   timestamptz,
  source      text not null check (btrim(source) <> ''),
  imported_at timestamptz not null default clock_timestamp(),
  unique (company_id, test_code, fingerprint)
);

alter table public.gie_campaign_imposed_certificates enable row level security;
revoke all on public.gie_campaign_imposed_certificates from public, anon, authenticated;
grant select on public.gie_campaign_imposed_certificates to authenticated;
grant all on public.gie_campaign_imposed_certificates to service_role;
drop policy if exists gie_campaign_imposed_certificates_read on public.gie_campaign_imposed_certificates;
create policy gie_campaign_imposed_certificates_read on public.gie_campaign_imposed_certificates
  for select to authenticated using (company_id = app.current_company_id());

create or replace function app.forbid_imposed_certificate_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a campaign certificate is a record, it is never modified nor deleted'
    using errcode = '42501', hint = 'imposed_certificate_immutable';
end
$$;

drop trigger if exists gie_campaign_imposed_certificates_immutable on public.gie_campaign_imposed_certificates;
create trigger gie_campaign_imposed_certificates_immutable
  before update or delete on public.gie_campaign_imposed_certificates
  for each row execute function app.forbid_imposed_certificate_mutation();

create or replace function public.import_gie_campaign_revoked_certificate(
  p_test_code   text,
  p_der_base64  text,
  p_fingerprint text,
  p_serial      text,
  p_subject_dn  text,
  p_not_before  timestamptz,
  p_not_after   timestamptz,
  p_source      text
)
returns public.gie_campaign_imposed_certificates
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company public.companies;
  v_row     public.gie_campaign_imposed_certificates;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  -- Toutes les sociétés naissent en mode test : ce n'est donc pas lui qui
  -- délimite la campagne, c'est le profil posé par
  -- gie_campaign_configure_company().
  if coalesce(v_company.b2_settings ->> 'campagne', '') <> 'VALID-PTV-001 v1.06' then
    raise exception 'a campaign certificate belongs to the campaign company'
      using errcode = '42501', hint = 'campaign_company_required';
  end if;
  -- Et un certificat de test ne vit qu'en mode test : c'est ce qui place ses
  -- envois en environnement VALIDATION.
  if not v_company.b2_test_mode then
    raise exception 'a campaign certificate belongs to a test-mode company'
      using errcode = '23514', hint = 'campaign_requires_test_mode';
  end if;
  if btrim(coalesce(p_source, '')) = '' then
    raise exception 'a campaign certificate must say where it comes from'
      using errcode = '23514', hint = 'campaign_certificate_source_required';
  end if;

  insert into public.gie_campaign_imposed_certificates
    (company_id, test_code, bal, der, fingerprint, serial, subject_dn, not_before, not_after, source)
  values
    (v_company.id, p_test_code, '02997@997.02.rss.fr', decode(p_der_base64, 'base64'),
     p_fingerprint, p_serial, coalesce(p_subject_dn, ''), p_not_before, p_not_after, p_source)
  on conflict (company_id, test_code, fingerprint) do nothing
  returning * into v_row;

  if v_row.id is null then
    select * into v_row from public.gie_campaign_imposed_certificates i
    where i.company_id = v_company.id and i.test_code = p_test_code and i.fingerprint = p_fingerprint;
  end if;
  return v_row;
end
$$;

comment on function public.import_gie_campaign_revoked_certificate(text, text, text, text, text, timestamptz, timestamptz, text) is
  'Enregistre un certificat révoqué FOURNI PAR LE GIE pour les tests 6.9.1.2 ou 6.9.1.4. L''analyse du DER est faite en amont par x509.ts. Refusé hors de la société de campagne, hors mode test, et sans source.';

revoke all on function public.import_gie_campaign_revoked_certificate(text, text, text, text, text, timestamptz, timestamptz, text) from public, anon;
grant execute on function public.import_gie_campaign_revoked_certificate(text, text, text, text, text, timestamptz, timestamptz, text) to authenticated, service_role;

-- Le certificat révoqué, présenté au transport sous la forme du sélecteur.
create or replace function public.gie_campaign_certificat_impose(p_test_code text, p_bal text)
returns table (
  certificate_id   uuid,
  der_base64       text,
  fingerprint      text,
  serial           text,
  subject_dn       text,
  bal              text,
  autorites_base64 text[],
  crl_base64       text,
  revocation_source text,
  retenu           boolean,
  motif            text,
  derogation       text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company public.companies;
  v_test    public.gie_campaign_tests;
  v_cert    public.gie_campaign_imposed_certificates;
  v_crl     public.gie_revocation_lists;
  v_auto    text[];
  v_refus   text;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  select t.* into v_test from public.gie_campaign_tests t where t.code = p_test_code;

  select array_agg(encode(a.der, 'base64') order by a.fetched_at) into v_auto
  from public.gie_certificates a
  where a.company_id = v_company.id and a.environment = 'VALIDATION'
    and a.role = 'autorite' and a.der is not null;

  select l.* into v_crl from public.gie_revocation_lists l
  where l.company_id = v_company.id and l.environment = 'VALIDATION'
  order by l.this_update desc nulls last, l.fetched_at desc
  limit 1;

  select i.* into v_cert from public.gie_campaign_imposed_certificates i
  where i.company_id = v_company.id and i.test_code = p_test_code and i.bal = p_bal
  order by i.imported_at desc
  limit 1;

  -- Chaque condition de la dérogation, nommée. Aucune ne se contourne.
  v_refus := case
    when v_test.code is null then format('Test « %s » inconnu de la campagne.', p_test_code)
    when not v_test.certificat_revoque then
      format('Le test %s n''impose aucun certificat révoqué : il chiffre avec le certificat ordinaire.', v_test.paragraphe)
    when coalesce(v_company.b2_settings ->> 'campagne', '') <> 'VALID-PTV-001 v1.06' then
      'La dérogation n''existe que pour la société de campagne VALID-PTV-001 v1.06.'
    when not v_company.b2_test_mode then
      'La dérogation n''existe qu''en environnement VALIDATION : la société n''est pas en mode test.'
    when p_bal is distinct from v_test.bal_imposee then
      format('Le test %s impose la BAL %s ; le flux part vers %s.', v_test.paragraphe, v_test.bal_imposee, p_bal)
    when v_cert.id is null then
      format('Aucun certificat révoqué fourni par le GIE n''est enregistré pour le test %s (« ceux fournis avec le plan de tests »).', v_test.paragraphe)
    when coalesce(cardinality(v_auto), 0) = 0 then
      'Aucun certificat d''autorité installé : la chaîne de confiance du certificat imposé ne peut pas être vérifiée (VALID-PTV-001 § 5.3).'
    else null
  end;

  return query select
    v_cert.id,
    case when v_refus is null then encode(v_cert.der, 'base64') end,
    coalesce(v_cert.fingerprint, ''),
    coalesce(v_cert.serial, ''),
    coalesce(v_cert.subject_dn, ''),
    p_bal,
    coalesce(v_auto, array[]::text[]),
    case when v_crl.der is null then null else encode(v_crl.der, 'base64') end,
    case when v_crl.id is null then 'aucune liste de révocation'
         else format('liste de révocation du %s', to_char(v_crl.this_update, 'YYYY-MM-DD')) end,
    v_refus is null,
    coalesce(v_refus,
      format('Certificat révoqué %s, fourni par le GIE (%s), imposé par VALID-PTV-001 v1.06 %s.',
             v_cert.serial, v_cert.source, v_test.paragraphe)),
    case when v_refus is null then
      format('VALID-PTV-001 v1.06 %s : chiffrement volontaire avec le certificat révoqué fourni par le GIE', v_test.paragraphe)
    end;
end
$$;

comment on function public.gie_campaign_certificat_impose(text, text) is
  'Le certificat révoqué que les tests 6.9.1.2 et 6.9.1.4 imposent, sous la forme du sélecteur ordinaire, avec la dérogation qui l''autorise. Refuse hors de ces deux tests, hors BAL 02997, hors mode test. Le sélecteur ordinaire, lui, ne change pas et continue de refuser tout certificat révoqué.';

revoke all on function public.gie_campaign_certificat_impose(text, text) from public, anon;
grant execute on function public.gie_campaign_certificat_impose(text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. La trace de campagne — une ligne par exécution.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_campaign_runs (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null default app.current_company_id()
                references public.companies (id) on delete cascade,
  test_code    text not null references public.gie_campaign_tests (code),
  started_at   timestamptz not null default clock_timestamp(),

  -- Annuaire (§ 5.5 et § 5.6).
  annuaire_dn           text not null default '',
  annuaire_attribut     text not null default '',
  annuaire_empreinte    text not null default '',
  annuaire_conforme     boolean,
  annuaire_verification text not null default '',

  -- Envoi (§ 6.5 et § 6.9).
  batch_id         uuid,
  transmission_id  uuid references public.transmissions (id) on delete set null,
  apercu_jeton     text not null default '',
  bal              text not null default '',
  file_id          text not null default '',
  filename         text not null default '',
  compression      boolean,
  chiffrement      boolean,
  content_description    text not null default '',
  encryption_software_id text not null default '',
  certificate_fingerprint text not null default '',
  certificate_serial      text not null default '',
  derogation_revocation   text not null default '',
  smtp_accepte      boolean,
  smtp_code         text not null default '',
  smtp_message      text not null default '',
  remote_message_id text not null default '',

  -- La confirmation de l'interlocuteur Validation : pour les Autres PS, c'est
  -- elle, et non un ARL, qui établit l'acceptation par le frontal (§ 6.2).
  validation_confirmee_le  timestamptz,
  validation_commentaire   text not null default '',

  created_at timestamptz not null default clock_timestamp(),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete set null (batch_id)
);

create index if not exists gie_campaign_runs_company_idx
  on public.gie_campaign_runs (company_id, started_at desc);
create index if not exists gie_campaign_runs_batch_idx
  on public.gie_campaign_runs (batch_id) where batch_id is not null;

alter table public.gie_campaign_runs enable row level security;
revoke all on public.gie_campaign_runs from public, anon, authenticated;
grant select on public.gie_campaign_runs to authenticated;
grant all on public.gie_campaign_runs to service_role;
drop policy if exists gie_campaign_runs_read on public.gie_campaign_runs;
create policy gie_campaign_runs_read on public.gie_campaign_runs
  for select to authenticated using (company_id = app.current_company_id());

-- Une trace ne se réécrit pas. Seule la confirmation de Validation se pose, une
-- fois, après coup — c'est un fait qui arrive plus tard, pas une correction.
create or replace function app.gie_campaign_runs_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'a campaign trace is never deleted'
      using errcode = '42501', hint = 'campaign_run_immutable';
  end if;

  -- Les clés étrangères en « set null » : si le lot ou la tentative disparaît,
  -- le lien se vide et la pièce reste. C'est la seule évolution admise pour
  -- ces deux colonnes, et seulement vers null.
  if (new.batch_id is distinct from old.batch_id and new.batch_id is not null)
     or (new.transmission_id is distinct from old.transmission_id and new.transmission_id is not null) then
    raise exception 'a campaign trace keeps the batch and attempt it was recorded against'
      using errcode = '42501', hint = 'campaign_run_immutable';
  end if;

  if (to_jsonb(new) - 'validation_confirmee_le' - 'validation_commentaire'
                    - 'batch_id' - 'transmission_id')
     is distinct from
     (to_jsonb(old) - 'validation_confirmee_le' - 'validation_commentaire'
                    - 'batch_id' - 'transmission_id') then
    raise exception 'only the Validation confirmation can be added to a campaign trace'
      using errcode = '42501', hint = 'campaign_run_immutable';
  end if;

  if old.validation_confirmee_le is not null
     and (new.validation_confirmee_le is distinct from old.validation_confirmee_le
          or new.validation_commentaire is distinct from old.validation_commentaire) then
    raise exception 'the Validation confirmation of this run is already recorded'
      using errcode = '42501', hint = 'campaign_run_immutable';
  end if;
  return new;
end
$$;

drop trigger if exists gie_campaign_runs_immutable on public.gie_campaign_runs;
create trigger gie_campaign_runs_immutable
  before update or delete on public.gie_campaign_runs
  for each row execute function app.gie_campaign_runs_append_only();

comment on table public.gie_campaign_runs is
  'Une ligne par exécution d''un test de VALID-PTV-001 v1.06 : annuaire ou envoi. Append-only ; seule la confirmation de l''interlocuteur Validation s''ajoute, une fois.';

create or replace function public.gie_campaign_record_directory_run(
  p_test_code    text,
  p_dn           text,
  p_attribut     text,
  p_empreinte    text,
  p_conforme     boolean,
  p_verification text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_id      uuid;
begin
  if v_company is null then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  if not exists (select 1 from public.gie_campaign_tests t
                 where t.code = p_test_code and t.nature = 'annuaire') then
    raise exception 'not a directory test: %', p_test_code
      using errcode = '22023', hint = 'campaign_test_mismatch';
  end if;
  insert into public.gie_campaign_runs
    (company_id, test_code, annuaire_dn, annuaire_attribut, annuaire_empreinte,
     annuaire_conforme, annuaire_verification)
  values (v_company, p_test_code, coalesce(p_dn, ''), coalesce(p_attribut, ''),
          coalesce(p_empreinte, ''), p_conforme, coalesce(p_verification, ''))
  returning id into v_id;
  return v_id;
end
$$;

create or replace function public.gie_campaign_record_send_run(
  p_test_code   text,
  p_batch_id    uuid,
  p_apercu_jeton text,
  p_bal         text,
  p_file_id     text,
  p_filename    text,
  p_compression boolean,
  p_chiffrement boolean,
  p_content_description    text,
  p_encryption_software_id text,
  p_certificate_fingerprint text,
  p_certificate_serial      text,
  p_derogation  text,
  p_smtp_accepte boolean,
  p_smtp_code    text,
  p_smtp_message text,
  p_remote_message_id text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_trans   uuid;
  v_id      uuid;
begin
  if v_company is null then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  if not exists (select 1 from public.gie_campaign_tests t
                 where t.code = p_test_code and t.nature = 'envoi') then
    raise exception 'not a sending test: %', p_test_code
      using errcode = '22023', hint = 'campaign_test_mismatch';
  end if;

  -- La tentative que ce passage vient de consigner : la plus récente du lot.
  select t.id into v_trans from public.transmissions t
  where t.company_id = v_company and t.batch_id = p_batch_id
  order by t.attempt_number desc
  limit 1;

  insert into public.gie_campaign_runs
    (company_id, test_code, batch_id, transmission_id, apercu_jeton, bal, file_id, filename,
     compression, chiffrement, content_description, encryption_software_id,
     certificate_fingerprint, certificate_serial, derogation_revocation,
     smtp_accepte, smtp_code, smtp_message, remote_message_id)
  values
    (v_company, p_test_code, p_batch_id, v_trans, coalesce(p_apercu_jeton, ''),
     coalesce(p_bal, ''), coalesce(p_file_id, ''), coalesce(p_filename, ''),
     p_compression, p_chiffrement, coalesce(p_content_description, ''),
     coalesce(p_encryption_software_id, ''), coalesce(p_certificate_fingerprint, ''),
     coalesce(p_certificate_serial, ''), coalesce(p_derogation, ''),
     p_smtp_accepte, coalesce(p_smtp_code, ''), coalesce(p_smtp_message, ''),
     coalesce(p_remote_message_id, ''))
  returning id into v_id;
  return v_id;
end
$$;

create or replace function public.gie_campaign_confirm(p_run_id uuid, p_commentaire text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if btrim(coalesce(p_commentaire, '')) = '' then
    raise exception 'say who confirmed, and how'
      using errcode = '23514', hint = 'campaign_confirmation_required';
  end if;
  update public.gie_campaign_runs r
     set validation_confirmee_le = clock_timestamp(),
         validation_commentaire  = p_commentaire
   where r.id = p_run_id and r.company_id = app.current_company_id();
  if not found then
    raise exception 'campaign run not found' using errcode = 'P0002', hint = 'campaign_run_not_found';
  end if;
end
$$;

comment on function public.gie_campaign_confirm(uuid, text) is
  'Consigne la confirmation de l''interlocuteur Validation — l''arrivée et l''acceptation du flux sur le frontal. Pour les Autres PS il n''y a pas d''ARL : c''est ce constat qui établit la réussite (VALID-PTV-001 § 6.2).';

revoke all on function public.gie_campaign_record_directory_run(text, text, text, text, boolean, text) from public, anon;
grant execute on function public.gie_campaign_record_directory_run(text, text, text, text, boolean, text) to authenticated, service_role;
revoke all on function public.gie_campaign_record_send_run(text, uuid, text, text, text, text, boolean, boolean, text, text, text, text, text, boolean, text, text, text) from public, anon;
grant execute on function public.gie_campaign_record_send_run(text, uuid, text, text, text, text, boolean, boolean, text, text, text, text, text, boolean, text, text, text) to authenticated, service_role;
revoke all on function public.gie_campaign_confirm(uuid, text) from public, anon;
grant execute on function public.gie_campaign_confirm(uuid, text) to authenticated, service_role;

-- La trace lisible : ce que l'on remet au dossier après chaque envoi.
create or replace view public.gie_campaign_trace
with (security_invoker = true)
as
select
  r.id                    as run_id,
  t.ordre,
  t.paragraphe,
  t.intitule,
  r.started_at            as date_heure,
  r.bal                   as bal_destinataire,
  r.file_id               as identifiant_fichier_b2,
  r.compression,
  r.chiffrement,
  r.certificate_fingerprint as certificat_empreinte,
  r.certificate_serial      as certificat_serie,
  nullif(r.derogation_revocation, '') as derogation,
  case
    when t.nature = 'annuaire' then null
    when r.smtp_accepte then 'accepté par le relais SMTP'
    else format('refusé : %s %s', r.smtp_code, r.smtp_message)
  end                     as resultat_smtp,
  ms.reference            as message_service_code,
  ms.received_at          as message_service_recu_le,
  coalesce(anr.kind, ar.kind)::text as avis_acheminement,
  case
    when t.nature = 'annuaire' then
      case when r.annuaire_conforme then 'installé et vérifié'
           else 'refusé : ' || r.annuaire_verification end
    when r.smtp_accepte is not true then
      'non émis : ' || coalesce(nullif(r.smtp_code, ''), 'refus avant envoi')
    when ms.id is not null then
      format('message de service %s reçu le %s', coalesce(nullif(ms.reference, ''), 'sans code'),
             to_char(ms.received_at, 'YYYY-MM-DD HH24:MI'))
        || case when t.certificat_revoque and ms.reference = '4000'
                then ' — attendu par le test' else '' end
    when r.validation_confirmee_le is not null then
      format('accepté par le frontal — confirmé par Validation le %s',
             to_char(r.validation_confirmee_le, 'YYYY-MM-DD HH24:MI'))
    when anr.id is not null then 'non remis (avis de non-remise)'
    when ar.id is not null then 'remis — acceptation à confirmer par Validation'
    else 'émis — en attente d''avis de remise et de la confirmation Validation'
  end                     as statut_final,
  r.validation_commentaire,
  t.code                  as test
from public.gie_campaign_runs r
join public.gie_campaign_tests t on t.code = r.test_code
left join lateral (
  select f.* from public.return_files f
  where f.batch_id = r.batch_id and f.kind = 'message_service' and f.received_at >= r.started_at
  order by f.received_at desc limit 1
) ms on true
left join lateral (
  select f.* from public.return_files f
  where f.batch_id = r.batch_id and f.kind = 'avis_non_remise' and f.received_at >= r.started_at
  order by f.received_at desc limit 1
) anr on true
left join lateral (
  select f.* from public.return_files f
  where f.batch_id = r.batch_id and f.kind = 'avis_remise' and f.received_at >= r.started_at
  order by f.received_at desc limit 1
) ar on true;

comment on view public.gie_campaign_trace is
  'Trace exploitable après chaque exécution : date et heure, test, BAL, identifiant du fichier B2, compression, chiffrement, certificat et empreinte, résultat SMTP, message de service, avis d''acheminement, statut final.';

grant select on public.gie_campaign_trace to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 7. Le profil de société de campagne.
--
-- La campagne tourne sur une société DÉDIÉE, jamais sur la société CNDA. Le
-- garde-fou : on ne configure qu'une société sans facture ni lot, ou déjà
-- marquée comme société de campagne. La société CNDA en porte : elle est
-- intouchable par construction.
-- ---------------------------------------------------------------------------
create or replace function public.gie_campaign_configure_company(
  p_bal            text,
  p_ps_number      text,
  p_recipient_type text,
  p_emitter_type   text default 'TP'
)
returns public.companies
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company public.companies;
  v_bal     public.gie_vl_mailboxes;
  v_logiciel text;
  v_editeur  text;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  if not app.is_admin() then
    raise exception 'only an administrator configures the campaign company'
      using errcode = '42501', hint = 'campaign_admin_required';
  end if;

  -- La société de recette CNDA se reconnaît au numéro d'agrément générique que
  -- seul le cahier de tests CNDA documente. Elle n'a, au sortir du seed, ni
  -- facture ni lot : sans ce contrôle, rien ne l'aurait protégée.
  if v_company.b2_agreement_number = 'TESTCNDA0100' then
    raise exception 'the CNDA test company never carries the GIE campaign profile'
      using errcode = '42501', hint = 'campaign_company_not_dedicated',
            detail = 'Cette société porte le numéro d''agrément générique des tests CNDA : c''est la société de recette CNDA, dont la zone message doit rester « TSF 1.0 - HK INVEST ».';
  end if;

  -- Toute autre société n'est configurable que vide de données métier, ou déjà
  -- marquée comme société de campagne (pour passer de 01996 à 02997).
  if coalesce(v_company.b2_settings ->> 'campagne', '') <> 'VALID-PTV-001 v1.06'
     and (exists (select 1 from public.patients p where p.company_id = v_company.id)
          or exists (select 1 from public.transport_jobs j where j.company_id = v_company.id)
          or exists (select 1 from public.invoices i where i.company_id = v_company.id)
          or exists (select 1 from public.transmission_batches b where b.company_id = v_company.id)) then
    raise exception 'only a dedicated company can carry the GIE campaign profile'
      using errcode = '42501', hint = 'campaign_company_not_dedicated',
            detail = 'Cette société porte déjà des patients, des transports, des factures ou des lots : elle n''est pas une société de campagne.';
  end if;

  select m.* into v_bal from public.gie_vl_mailboxes m where m.bal = p_bal and m.famille = 'AMO';
  if not found then
    raise exception 'unknown AMO mailbox of the Validation front-end: %', p_bal
      using errcode = '22023', hint = 'campaign_mailbox_unknown';
  end if;
  if coalesce(p_ps_number, '') !~ '^[0-9]{9}$' then
    raise exception 'the PS number must be nine digits'
      using errcode = '22023', hint = 'campaign_ps_number_invalid';
  end if;
  if coalesce(p_recipient_type, '') !~ '^[A-Z]{2}$' or coalesce(p_emitter_type, '') !~ '^[A-Z]{2}$' then
    raise exception 'emitter and recipient types are two capital letters'
      using errcode = '22023', hint = 'campaign_type_invalid';
  end if;

  select p.valeur into v_logiciel from public.gie_campaign_parameters p where p.cle = 'logiciel';
  select p.valeur into v_editeur  from public.gie_campaign_parameters p where p.cle = 'editeur';

  update public.companies c set
    am_number              = p_ps_number,
    b2_emitter_number      = p_ps_number,
    b2_emitter_type        = p_emitter_type,
    b2_recipient_type      = p_recipient_type,
    -- Le centre du numéro destinataire : « 000 », d'où 00000001000996 et
    -- 00000002000997 au § 3.1.
    b2_centre_informatique = '000',
    -- VALIDATION : certificats de test, profil « IRISTEST/B2 » (ETS-DT-001 § 6.3.2).
    b2_test_mode           = true,
    b2_software_name       = v_logiciel,
    b2_publisher_name      = v_editeur,
    -- ETS-DT-003 [0661] : sans certificat CNDA, les douze premiers caractères
    -- de la raison sociale de l'éditeur. Pas le numéro générique CNDA, qui
    -- n'est documenté que pour les tests CNDA.
    b2_agreement_number    = upper(left(v_editeur, 12)),
    b2_settings            = coalesce(c.b2_settings, '{}'::jsonb) || jsonb_build_object(
      'campagne', 'VALID-PTV-001 v1.06',
      'regime', v_bal.regime,
      'caisse', v_bal.caisse,
      'destinataire', split_part(v_bal.bal, '@', 1)),
    updated_at             = now()
  where c.id = v_company.id
  returning * into v_company;

  return v_company;
end
$$;

comment on function public.gie_campaign_configure_company(text, text, text, text) is
  'Donne à la société de l''utilisateur (administrateur) le profil de la campagne VALID-PTV-001 v1.06 : routage vers une BAL AMO du frontal VL, centre 000, mode test, zone message « logiciel - éditeur ». Refuse la société de recette CNDA (numéro d''agrément TESTCNDA0100) et toute société qui porte déjà des données métier sans être marquée campagne.';

revoke all on function public.gie_campaign_configure_company(text, text, text, text) from public, anon;
grant execute on function public.gie_campaign_configure_company(text, text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 8. Les contrôles, test par test.
--
-- `categorie` sépare ce qui ne dépend que de TSF (« local ») de ce qu'on attend
-- de l'extérieur — le GIE, l'interlocuteur Validation, le réseau
-- (« externe »). C'est ce qui permet de dire, pour chaque test : prêt
-- localement, paramètre manquant, exécutable ou non.
-- ---------------------------------------------------------------------------
create or replace function public.gie_campaign_checks(
  p_test_code text,
  p_batch_id  uuid default null
)
returns table (controle text, categorie text, ok boolean, detail text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company  public.companies;
  v_test     public.gie_campaign_tests;
  v_zone     text;
  v_attendue text;
  v_dest     text;
  v_bal      text;
  v_box      public.gie_vl_mailboxes;
  v_sel      record;
  v_imp      record;
  v_file     public.transmission_files;
  v_ligne0   text;
  v_err      integer;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  select t.* into v_test from public.gie_campaign_tests t where t.code = p_test_code;
  if not found then
    raise exception 'unknown campaign test: %', p_test_code
      using errcode = '22023', hint = 'campaign_test_unknown';
  end if;

  return query select 'profil_campagne', 'local',
    coalesce(v_company.b2_settings ->> 'campagne', '') = 'VALID-PTV-001 v1.06',
    case when coalesce(v_company.b2_settings ->> 'campagne', '') = 'VALID-PTV-001 v1.06'
      then 'Société de campagne dédiée.'
      else 'La société n''a pas le profil de campagne : gie_campaign_configure_company().' end;

  return query select 'environnement_validation', 'local', v_company.b2_test_mode,
    case when v_company.b2_test_mode then 'Mode test : certificats VALIDATION, profil IRISTEST/B2.'
      else 'La société n''est pas en mode test : ses envois chercheraient des certificats de production.' end;

  if v_test.nature = 'annuaire' then
    return query select 'annuaire_reference', 'local',
      exists (select 1 from public.gie_directory_endpoints e
              where e.environment = 'VALIDATION'
                and e.purpose = case when p_test_code = 'ANNUAIRE_LCR' then 'revocation' else 'certificat' end),
      'DN et attribut lus dans gie_directory_endpoints (VALID-PTV-001 v1.06 § 5.5 / § 5.6).';

    -- Le certificat se juge sur sa signature, la liste de révocation aussi :
    -- elle arrive par un annuaire en clair, et une liste non authentifiée
    -- pourrait avoir perdu un numéro révoqué en chemin.
    return query select 'autorites_installees', 'externe',
      exists (select 1 from public.gie_certificates a
              where a.company_id = v_company.id and a.environment = 'VALIDATION'
                and a.role = 'autorite'),
      case when p_test_code = 'ANNUAIRE_LCR'
        then 'AC FACTURATION-TEST installée au préalable (§ 5.3) : sans elle, la signature de la liste ne peut pas être vérifiée.'
        else 'AC Racine et AC FACTURATION-TEST installées au préalable (§ 5.3) : sans elles, « signé par l''OSI » ne peut pas être vérifié.'
      end;
    return;
  end if;

  -- === Envois ===============================================================
  if v_test.conditionnel then
    return query select 'test_demande', 'externe',
      coalesce((select p.valeur from public.gie_campaign_parameters p
                where p.cle = 'tests_non_chiffres_demandes'), 'non') = 'oui',
      'Les tests non chiffrés du § 6.9.2 ne se passent que si l''interlocuteur Validation les demande.';
  end if;

  v_zone := app.b2_zone_message(v_company);
  select (select p.valeur from public.gie_campaign_parameters p where p.cle = 'logiciel')
         || ' - ' ||
         (select p.valeur from public.gie_campaign_parameters p where p.cle = 'editeur')
    into v_attendue;
  return query select 'zone_message', 'local', v_zone = v_attendue,
    format('Zone message du type 000 (pos. 92-128) : « %s », attendu « %s » (§ 6.4).', v_zone, v_attendue);

  return query select 'identite_emetteur', 'externe',
    coalesce(v_company.am_number, '') ~ '^[0-9]{9}$' and coalesce(v_company.b2_recipient_type, '') <> '',
    format('Numéro émetteur « %s », type destinataire « %s » : à déclarer sur le frontal VL et à confirmer par l''interlocuteur Validation (§ 6.3.1).',
           coalesce(v_company.am_number, ''), coalesce(v_company.b2_recipient_type, ''));

  v_dest := app.b2_company_recipient_number(v_company);
  v_bal  := substring(v_dest from 7 for 2) || substring(v_dest from 12 for 3)
            || '@' || substring(v_dest from 12 for 3) || '.' || substring(v_dest from 7 for 2)
            || '.' || coalesce(nullif(btrim(coalesce(v_company.b2_settings ->> 'domaine_rsv', '')), ''), 'rss.fr');
  select m.* into v_box from public.gie_vl_mailboxes m where m.bal = v_bal and m.famille = 'AMO';
  return query select 'bal_frontal_vl', 'local',
    v_box.bal is not null and (v_test.bal_imposee is null or v_test.bal_imposee = v_bal),
    case
      when v_box.bal is null then format('La BAL « %s » n''est pas une BAL AMO du frontal VL (§ 3.1).', v_bal)
      when v_test.bal_imposee is not null and v_test.bal_imposee <> v_bal then
        format('Le test %s impose %s ; la société route vers %s.', v_test.paragraphe, v_test.bal_imposee, v_bal)
      else format('BAL %s, numéro destinataire %s.', v_bal, v_box.numero_destinataire)
    end;

  -- La garde `encryption_id_unassigned` refuse tout envoi réel sans lui.
  return query select 'identifiant_chiffrement', 'externe',
    coalesce(v_company.gie_encryption_software_id, '') <> '',
    case when coalesce(v_company.gie_encryption_software_id, '') <> ''
      then format('Identifiant du logiciel de chiffrement : %s (en-tête X-SV_CHIFFREMENT).', v_company.gie_encryption_software_id)
      else 'Identifiant du logiciel de chiffrement non attribué : ETS-DT-001 § 6.3.1.1, étape 5, avant les tests.' end;

  if v_test.chiffrement then
    return query select 'annuaire_passe', 'externe',
      exists (select 1 from public.gie_campaign_runs r
              where r.company_id = v_company.id and r.test_code = 'ANNUAIRE_CERTIFICAT'
                and r.annuaire_conforme and r.annuaire_dn ilike 'cn=' || v_bal || ',%')
      and exists (select 1 from public.gie_campaign_runs r
                  where r.company_id = v_company.id and r.test_code = 'ANNUAIRE_LCR' and r.annuaire_conforme),
      format('Tests 5.5 (certificat de %s) et 5.6 (liste de révocation) passés : « avant de procéder à un chiffrement, le système doit avoir téléchargé… » (§ 5.1).', v_bal);

    select * into v_sel from app.certificat_chiffrement_actif(v_bal);
    if v_test.certificat_revoque then
      select * into v_imp from public.gie_campaign_certificat_impose(p_test_code, v_bal);
      return query select 'certificat_revoque_impose', 'externe', v_imp.retenu, v_imp.motif;
      return query select 'certificat_de_renvoi', 'externe', coalesce(v_sel.retenu, false),
        'Certificat valide pour le renvoi après le 4000 : ' || coalesce(v_sel.motif, '');
    else
      return query select 'certificat', 'externe', coalesce(v_sel.retenu, false), coalesce(v_sel.motif, '');
    end if;
  end if;

  -- === Le lot, quand on en désigne un =======================================
  if p_batch_id is not null then
    select count(*) into v_err from public.b2_file_preflight(p_batch_id) p where p.severity = 'error';
    return query select 'lot_controle', 'local', v_err = 0,
      format('%s anomalie(s) bloquante(s) au contrôle avant envoi.', v_err);

    select f.* into v_file from public.transmission_files f
    where f.batch_id = p_batch_id and f.company_id = v_company.id
    limit 1;
    v_ligne0 := split_part(coalesce(v_file.content, ''), E'\n', 1);

    return query select 'fichier_zone_message', 'local',
      btrim(substring(v_ligne0 from 92 for 37)) = v_attendue,
      format('Le fichier porte « %s » en positions 92-128.', btrim(substring(v_ligne0 from 92 for 37)));

    -- Le fichier est figé à sa production ; l'adresse, elle, se compose à
    -- l'envoi. Si le routage de la société a changé entre-temps, les deux ne
    -- désignent plus la même caisse, et le frontal rejetterait le fichier.
    return query select 'fichier_destinataire', 'local',
      v_box.bal is not null and substring(v_ligne0 from 28 for 14) = v_box.numero_destinataire,
      format('Numéro destinataire du fichier « %s », attendu par %s : « %s ».',
             substring(v_ligne0 from 28 for 14), coalesce(v_box.bal, v_bal), coalesce(v_box.numero_destinataire, '—'));
  end if;
end
$$;

comment on function public.gie_campaign_checks(text, uuid) is
  'Les contrôles d''un test de la campagne, avec leur catégorie : « local » ne dépend que de TSF, « externe » attend le GIE, Validation ou le réseau. Avec un lot, contrôle aussi le fichier figé contre la BAL.';

revoke all on function public.gie_campaign_checks(text, uuid) from public, anon;
grant execute on function public.gie_campaign_checks(text, uuid) to authenticated, service_role;

create or replace function public.gie_campaign_readiness_by_test()
returns table (
  ordre               smallint,
  code                text,
  paragraphe          text,
  intitule            text,
  pret_localement     boolean,
  parametres_manquants text[],
  executable          boolean
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  t public.gie_campaign_tests;
begin
  for t in select * from public.gie_campaign_tests order by gie_campaign_tests.ordre loop
    return query
    select t.ordre, t.code, t.paragraphe, t.intitule,
      coalesce(bool_and(c.ok) filter (where c.categorie = 'local'), true),
      coalesce(array_agg(c.detail order by c.controle) filter (where not c.ok and c.categorie = 'externe'),
               array[]::text[]),
      coalesce(bool_and(c.ok), true)
    from public.gie_campaign_checks(t.code) c;
  end loop;
end
$$;

comment on function public.gie_campaign_readiness_by_test() is
  'Pour chaque test de la campagne : prêt localement, paramètres manquants, exécutable. La configuration du transport — accès au RSV — est vérifiée en plus par /campagne/apercu, qui la voit.';

revoke all on function public.gie_campaign_readiness_by_test() from public, anon;
grant execute on function public.gie_campaign_readiness_by_test() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 9. Les messages de service — ETS-DT-001 § 5.2.2.
--
-- Le classement ne regardait que le nom de fichier (2111, 531, 900). Or :
--
--   RG_PR600 : « la détermination du type de message est réalisée à partir de
--   la nature du champ Content-Description » — « Service » en premier
--   sous-champ signifie un message de service ;
--   RG_PR602 : le type en est le 2e sous-champ (REJET_CHIFFREMENT, REJET_SMTP,
--   REJET_FICHIER), et « le motif du rejet est systématiquement référencé par
--   un code rejet présent dans le 4e sous-champ du subject ».
--
-- Un 4000 « Flux chiffré en erreur » — celui que les tests 6.9.1.2 et 6.9.1.4
-- provoquent — n'était donc jamais reconnu. Cette version le reconnaît par ses
-- en-têtes, et garde tout le reste à l'identique : l'avis d'acheminement passe
-- toujours en premier, le rattachement par In-Reply-To prime toujours.
-- ---------------------------------------------------------------------------
create or replace function app.service_message_code(p_headers jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  -- « IR/exercice/compostage/code rejet » (annexe A3-2).
  select nullif(btrim(split_part(coalesce(p_headers ->> 'Subject', ''), '/', 4)), '');
$$;

create or replace function public.classify_return_file(
  p_filename    text,
  p_content     text,
  p_in_reply_to text default '',
  p_headers     jsonb default '{}'::jsonb
)
returns table (
  kind       public.return_file_kind,
  reference  text,
  batch_id   uuid,
  confidence text,
  rationale  text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_head    text;
  v_ident   text;
  v_ref     text;
  v_batch   uuid;
  v_b2      boolean := false;
  v_reply   text := btrim(coalesce(p_in_reply_to, ''));
  v_par     text := '';
  v_notice  public.return_file_kind;
  v_desc    text := upper(btrim(coalesce(p_headers ->> 'Content-Description', '')));
  v_service boolean;
  v_code    text;
begin
  -- === 1. Le chemin documenté : le sujet du message aller =================
  if v_reply <> '' then
    select t.batch_id into v_batch
    from public.transmissions t
    where t.company_id = v_company and t.smtp_subject = v_reply
    order by t.created_at desc
    limit 1;
    if v_batch is not null then
      v_par := 'In-Reply-To';
    end if;
  end if;

  -- === 2. Recours : l'identification de fichier du type 000 ===============
  v_head := split_part(coalesce(p_content, ''), E'\n', 1);
  v_b2   := length(v_head) = 128;

  if v_batch is null and v_b2 then
    v_ident := btrim(substring(v_head from 50 for 6));
    if v_ident ~ '^[0-9]+$' then
      select b.id into v_batch
      from public.transmission_batches b
      where b.company_id = v_company
        and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
        and substring(b.number from '[0-9]+$')::bigint = v_ident::bigint
      order by b.created_at desc
      limit 1;
      if v_batch is not null then
        v_par := 'identification de fichier';
      end if;
    end if;
  end if;

  -- === 3. La famille ======================================================
  --
  -- L'avis passe en premier : il n'a pas d'en-tête B2, et le chercher chez lui
  -- reviendrait à le déclarer inconnu sans l'avoir regardé.
  v_notice := app.delivery_notice_kind(p_headers, p_content);

  -- RG_PR600 : « SERVICE » en premier sous-champ de la description.
  v_service := split_part(v_desc, '/', 1) = 'SERVICE';
  v_code    := case when v_service then app.service_message_code(p_headers) end;
  if v_code is not null and v_code !~ '^[0-9]{3,4}$' then
    v_code := null;
  end if;

  v_ref := coalesce(
    v_code,
    (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1]);

  return query select
    coalesce(
      v_notice,
      case
        when v_service              then 'message_service'::public.return_file_kind
        when v_ref = '2111'         then 'message_service'::public.return_file_kind
        when v_ref in ('531','900') then 'rsp'::public.return_file_kind
        else 'inconnu'::public.return_file_kind
      end),
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_notice is not null and v_batch is not null then v_par || ' et rapport d''acheminement'
      when v_notice is not null                          then 'rapport d''acheminement seul'
      when v_service and v_batch is not null             then v_par || ' et description de contenu'
      when v_service                                     then 'description de contenu seule'
      when v_ref is not null and v_batch is not null     then v_par || ' et nom de fichier'
      when v_batch is not null                           then v_par || ' seul'
      when v_ref is not null                             then 'nom de fichier seul'
      else 'aucun signal exploitable'
    end,
    case
      when v_notice = 'avis_non_remise' then
        'Rapport d''acheminement en échec (RFC 3464, action « failed »). Le message n''est PAS parvenu à la boîte du destinataire.'
      when v_notice = 'avis_remise' then
        'Rapport d''acheminement positif (RFC 3464). Pour un « autres PS », c''est la seule preuve de remise qui existe : il n''y a pas d''ARL.'
      when v_service then
        format('Message de service « %s » (ETS-DT-001 RG_PR600), code rejet %s (RG_PR602, 4e sous-champ du sujet)%s%s.',
               coalesce(nullif(split_part(v_desc, '/', 2), ''), 'type non précisé'),
               coalesce(v_code, 'absent du sujet'),
               case when left(coalesce(v_code, ''), 1) = '4' then ' — rejet de chiffrement' else '' end,
               case when v_par = 'In-Reply-To' then format(', rattaché par le sujet du message aller « %s »', v_reply)
                    when v_reply <> '' then format(', mais aucune transmission ne porte le sujet « %s »', v_reply)
                    else '' end)
      when v_par = 'In-Reply-To' then
        format('Rattaché par le sujet du message aller « %s », comme le prévoit ETS-DT-001 § 3.3.', v_reply)
      when v_par = 'identification de fichier' then
        format('En-tête B2 lisible, identification « %s », rattachée au lot émis correspondant.', v_ident)
      when v_reply <> '' then
        format('Le message cite « %s » en In-Reply-To, mais aucune transmission de cette société ne porte ce sujet.', v_reply)
      when not v_b2 then
        'Ni In-Reply-To exploitable, ni rapport d''acheminement, ni enregistrement B2 de 128 caractères en tête : le contenu est conservé sans rattachement.'
      else
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
    end;
end
$$;

comment on function public.classify_return_file(text, text, text, jsonb) is
  'Classe un retour et le rattache à son lot. Reconnaît d''abord les avis de remise et de non-remise, puis les messages de service par leur description de contenu (ETS-DT-001 RG_PR600) et leur code rejet dans le 4e sous-champ du sujet (RG_PR602), enfin les références dans le nom de fichier. Le rattachement par In-Reply-To prime.';
