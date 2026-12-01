-- =============================================================================
-- 20260903120000_gie_campaign_prerequisites
-- Identifiant de chiffrement, annuaire, certificats et révocation : la place
-- est faite, rien n'est inventé.
-- Rollback : supabase/rollback/20260903120000_gie_campaign_prerequisites.sql
--
-- CE QUE CE LOT FAIT, ET CE QU'IL NE FAIT PAS
--
-- Il ne chiffre rien. Le module de chiffrement — AES-128-CBC, clé de session
-- sous RSA 2048, objet CMS non signé selon la RFC 5751 — reste à écrire, et il
-- ne peut être éprouvé qu'avec les certificats de test que le GIE remet avec le
-- plan de tests.
--
-- Il pose ce qui peut l'être sans eux : l'état « non attribué » de l'identifiant
-- de chiffrement, les points d'accès à l'annuaire tels que les documents les
-- écrivent, la forme d'un certificat et d'une liste de révocation, les six
-- vérifications d'ETS-DT-001 § 6.2.4 déclarées et non implémentées, et une
-- fonction qui dit à tout moment ce qui manque encore.
--
-- LE PRINCIPE QUI TIENT TOUT
--
-- Une donnée non communiquée reste VIDE et se déclare vide. Une valeur
-- plausible saisie « en attendant » est pire qu'une absence : elle passe les
-- contrôles, part sur le réseau, et ne se distingue d'une vraie qu'au rejet.
--
-- Les tables de certificats et de listes de révocation sont donc créées VIDES,
-- comme le sont déjà `noemie_field_layout` et `tod_entries`. Les points d'accès
-- à l'annuaire, eux, sont renseignés : ce ne sont pas des inventions mais des
-- citations, et chacun porte sa source.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- L'identifiant du logiciel de chiffrement.
--
-- ETS-DT-001 § 4.1.6.1 : il se porte en extension SMTP, « X-SV_CHIFFREMENT:
-- Identifiant ». § 6.3.1.1 décrit comment on l'obtient : l'éditeur fait évoluer
-- son logiciel, développe ses jeux de tests, contacte le Centre de Service pour
-- planifier la campagne, et c'est à l'étape 5 que « le GIE SESAM-Vitale attribue
-- un identifiant à l'éditeur ».
--
-- Nous n'en avons donc pas, et nous n'en aurons pas avant d'avoir passé les
-- tests. La chaîne vide EST l'état « non attribué » : c'est une valeur de plein
-- droit, pas une case oubliée.
-- ---------------------------------------------------------------------------
alter table public.companies
  add column if not exists gie_encryption_software_id text not null default '';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'companies_gie_encryption_software_id'
  ) then
    alter table public.companies
      add constraint companies_gie_encryption_software_id
      check (gie_encryption_software_id = ''
             or gie_encryption_software_id ~ '^[A-Za-z0-9._-]{1,64}$');
  end if;
end
$$;

comment on column public.companies.gie_encryption_software_id is
  'Identifiant du logiciel de chiffrement, attribué par le GIE à l''issue des tests (ETS-DT-001 § 6.3.1.1) et porté en en-tête X-SV_CHIFFREMENT. La chaîne vide signifie « non attribué » : c''est un état légitime, et aucun envoi réel ne part tant qu''il dure.';

-- ---------------------------------------------------------------------------
-- Les points d'accès à l'annuaire de l'IGC OSI.
--
-- Ces valeurs sont CITÉES, pas devinées : ETS-DT-001 § 6.2.2 et § 6.2.3 pour la
-- production, VALID-PTV-001 § 5.5 et § 5.6 pour la validation. Elles restent en
-- table plutôt qu'en dur parce que le GIE peut les changer, et parce qu'une
-- valeur qu'on peut corriger sans recompiler est une valeur qu'on corrige.
--
-- Le gabarit porte « {bal} » là où s'insère l'adresse de la boîte utilisée pour
-- les envois. La substitution appartient au client LDAP, qui n'existe pas
-- encore.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_directory_endpoints (
  id          text primary key,
  environment text not null check (environment in ('VALIDATION', 'PRODUCTION')),
  purpose     text not null check (purpose in ('certificat', 'revocation')),
  host        text not null check (btrim(host) <> ''),
  dn_template text not null check (btrim(dn_template) <> ''),
  attribute   text not null check (btrim(attribute) <> ''),
  source      text not null check (btrim(source) <> '')
);

alter table public.gie_directory_endpoints enable row level security;
revoke all on public.gie_directory_endpoints from public, anon, authenticated;
grant select on public.gie_directory_endpoints to authenticated;
grant all on public.gie_directory_endpoints to service_role;

drop policy if exists gie_directory_endpoints_read on public.gie_directory_endpoints;
create policy gie_directory_endpoints_read on public.gie_directory_endpoints
  for select to authenticated using (true);

insert into public.gie_directory_endpoints
  (id, environment, purpose, host, dn_template, attribute, source)
values
  ('production_certificat', 'PRODUCTION', 'certificat',
   'ldap://annuaire.sesam-vitale.fr',
   'cn={bal},ou=AC-FACTURATION,ou=AC-SESAM-VITALE-2034,o=sesam-vitale,c=fr',
   'userCertificate;binary',
   'ETS-DT-001 v01.52.00 § 6.2.2'),
  ('production_revocation', 'PRODUCTION', 'revocation',
   'ldap://annuaire.sesam-vitale.fr',
   'cn=AC-FACTURATION,ou=AC-FACTURATION,ou=AC-SESAM-VITALE-2034,o=sesam-vitale,c=fr',
   'certificateRevocationList;binary',
   'ETS-DT-001 v01.52.00 § 6.2.3'),
  ('validation_certificat', 'VALIDATION', 'certificat',
   'ldap://annuaire.sesam-vitale.fr',
   'cn={bal},ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr',
   'userCertificate',
   'VALID-PTV-001 v1.05 § 5.5'),
  ('validation_revocation', 'VALIDATION', 'revocation',
   'ldap://annuaire.sesam-vitale.fr',
   'cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr',
   'certificateRevocationList',
   'VALID-PTV-001 v1.05 § 5.6')
on conflict (id) do update set
  host = excluded.host, dn_template = excluded.dn_template,
  attribute = excluded.attribute, source = excluded.source;

comment on table public.gie_directory_endpoints is
  'Points d''accès à l''annuaire de l''IGC OSI, cités d''ETS-DT-001 § 6.2.2-6.2.3 et de VALID-PTV-001 § 5.5-5.6. En table et non en dur : le GIE peut les changer.';

-- ---------------------------------------------------------------------------
-- Les certificats et les listes de révocation.
--
-- Créés VIDES. Nous n'avons ni le certificat des caisses du frontal de
-- validation, ni les certificats révoqués que le GIE remet avec le plan de
-- tests. Y placer un certificat fabriqué ferait passer les vérifications sur
-- une matière fausse — le contraire de ce qu'un magasin de certificats sert à
-- établir.
-- ---------------------------------------------------------------------------
create table if not exists public.gie_certificates (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null default app.current_company_id()
                    references public.companies (id) on delete cascade,
  environment  text not null check (environment in ('VALIDATION', 'PRODUCTION')),
  -- Adresse de la boîte de l'AM à laquelle ce certificat appartient.
  bal          text not null check (btrim(bal) <> ''),
  subject_dn   text not null default '',
  serial       text not null default '',
  fingerprint  text not null default '',
  not_before   timestamptz,
  not_after    timestamptz,
  -- Le certificat lui-même, tel qu'il a été téléchargé. Binaire : le résultat
  -- du chiffrement l'est aussi, « pas d'encodage base 64 » (§ 6.2.4).
  der          bytea,
  fetched_at   timestamptz not null default now(),
  revoked      boolean not null default false,
  created_at   timestamptz not null default now(),
  unique (company_id, environment, bal, fingerprint)
);

alter table public.gie_certificates enable row level security;
revoke all on public.gie_certificates from public, anon, authenticated;
grant select on public.gie_certificates to authenticated;
grant all on public.gie_certificates to service_role;

drop policy if exists gie_certificates_select_own on public.gie_certificates;
create policy gie_certificates_select_own on public.gie_certificates
  for select to authenticated using (company_id = app.current_company_id());

comment on table public.gie_certificates is
  'Magasin local des certificats de chiffrement des AM, alimenté depuis l''annuaire LDAP. Vide tant que l''accès à l''annuaire n''est pas ouvert : un certificat fabriqué ferait passer les vérifications sur une matière fausse.';

create table if not exists public.gie_revocation_lists (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null default app.current_company_id()
                   references public.companies (id) on delete cascade,
  environment text not null check (environment in ('VALIDATION', 'PRODUCTION')),
  issuer_dn   text not null check (btrim(issuer_dn) <> ''),
  this_update timestamptz,
  next_update timestamptz,
  entry_count integer not null default 0 check (entry_count >= 0),
  der         bytea,
  fetched_at  timestamptz not null default now(),
  created_at  timestamptz not null default now()
);

alter table public.gie_revocation_lists enable row level security;
revoke all on public.gie_revocation_lists from public, anon, authenticated;
grant select on public.gie_revocation_lists to authenticated;
grant all on public.gie_revocation_lists to service_role;

drop policy if exists gie_revocation_lists_select_own on public.gie_revocation_lists;
create policy gie_revocation_lists_select_own on public.gie_revocation_lists
  for select to authenticated using (company_id = app.current_company_id());

comment on table public.gie_revocation_lists is
  'Listes de révocation téléchargées depuis l''annuaire. Vide tant que l''accès n''est pas ouvert. Le comportement à tenir quand la liste est INACCESSIBLE n''est documenté nulle part : refuser est le choix prudent, à confirmer auprès du GIE.';

-- ---------------------------------------------------------------------------
-- Les six vérifications, déclarées et non implémentées.
--
-- ETS-DT-001 § 6.2.4 les énumère, et le logiciel doit les faire AVANT de
-- chiffrer. Les inscrire ici sans les écrire n'est pas un aveu d'impuissance :
-- c'est ce qui permet à `gie_campaign_readiness()` de dire précisément ce qui
-- manque, plutôt que de laisser croire que le sujet est traité.
-- ---------------------------------------------------------------------------
create table if not exists public.certificate_check_rules (
  code        text primary key,
  label       text not null check (btrim(label) <> ''),
  implemented boolean not null default false,
  blocks_send boolean not null default true,
  source      text not null check (btrim(source) <> ''),
  note        text not null default ''
);

alter table public.certificate_check_rules enable row level security;
revoke all on public.certificate_check_rules from public, anon, authenticated;
grant select on public.certificate_check_rules to authenticated;
grant all on public.certificate_check_rules to service_role;

drop policy if exists certificate_check_rules_read on public.certificate_check_rules;
create policy certificate_check_rules_read on public.certificate_check_rules
  for select to authenticated using (true);

insert into public.certificate_check_rules (code, label, implemented, blocks_send, source, note) values
  ('chaine_de_confiance', 'Contrôle de parenté du certificat', false, true,
   'ETS-DT-001 v01.52.00 § 6.2.4',
   'Exige les certificats de l''AC Racine et de l''AC FACTURATION-TEST, que VALID-PTV-001 § 5.3 fait installer au préalable.'),
  ('validite_dates', 'Dates de début et de fin de validité, incluant la date du jour', false, true,
   'ETS-DT-001 v01.52.00 § 6.2.4',
   'ETS-DT-001 § 6.2.2 ajoute la reprise du certificat environ 15 jours avant la fin de validité.'),
  ('non_revoque', 'Certificat absent de la liste de révocation', false, true,
   'ETS-DT-001 v01.52.00 § 6.2.4',
   'Deux des quatre tests chiffrés du § 6.9.1 portent précisément sur un certificat révoqué.'),
  ('objet_du_certificat', 'Champ Objet : C=FR, O=GIE-SESAM-VITALE, OU=AC-FACTURATION, CN=adresse du destinataire', false, true,
   'ETS-DT-001 v01.52.00 § 6.2.4',
   'VALID-PTV-001 § 5.5 donne la forme de validation : O=SESAM-VITALE-TEST-2034, OU=AC-FACTURATION-TEST.'),
  ('subject_alt_name', 'SubjectAltName portant l''adresse XXYYY@YYY.XX.rss.fr', false, true,
   'ETS-DT-001 v01.52.00 § 6.2.4',
   'Cette adresse est celle que b2_smtp_envelope() dérive déjà du fichier : les deux doivent coïncider.'),
  ('key_usage', 'Key Usage critique : Digital Signature, KeyEncipherment, NonRepudiation', false, true,
   'ETS-DT-001 v01.52.00 § 6.2.4', '')
on conflict (code) do update set
  label = excluded.label, source = excluded.source, note = excluded.note;

comment on table public.certificate_check_rules is
  'Les six vérifications qu''ETS-DT-001 § 6.2.4 impose AVANT de chiffrer. Toutes déclarées non implémentées : le module de chiffrement n''existe pas, et il ne peut être éprouvé qu''avec les certificats de test du GIE.';

-- ---------------------------------------------------------------------------
-- Ce qui manque encore pour la campagne, en toutes lettres.
--
-- Une ligne par prérequis, avec ce qui le débloque. C'est l'écran qu'on
-- regarde avant d'appeler le Centre de Service, et le document qu'on joint
-- quand on demande où l'on en est.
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

  return query
  select 'Certificat de chiffrement de l''AM',
         exists (select 1 from public.gie_certificates c
                 where c.company_id = v_company.id and not c.revoked),
         case when exists (select 1 from public.gie_certificates c
                           where c.company_id = v_company.id)
              then format('%s certificat(s) au magasin local.',
                          (select count(*) from public.gie_certificates c
                           where c.company_id = v_company.id))
              else 'Magasin vide. Aucun certificat n''est fabriqué en attendant : il ferait passer les vérifications sur une matière fausse.'
         end,
         'Accès au Réseau SESAM-Vitale, puis téléchargement LDAP (VALID-PTV-001 § 5.5).';

  return query
  select 'Liste de révocation',
         exists (select 1 from public.gie_revocation_lists l
                 where l.company_id = v_company.id),
         case when exists (select 1 from public.gie_revocation_lists l
                           where l.company_id = v_company.id)
              then 'Une liste au moins a été téléchargée.'
              else 'Aucune liste téléchargée.'
         end,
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

comment on function public.gie_campaign_readiness() is
  'Ce qui manque pour la campagne VALID-PTV-001, prérequis par prérequis, avec ce qui débloque chacun. Distingue ce qui dépend du GIE de ce qui ne dépend que de nous.';

revoke all on function public.gie_campaign_readiness() from public, anon;
grant execute on function public.gie_campaign_readiness() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le journal refuse un envoi réel tant que l'identifiant n'est pas attribué.
--
-- Le précédent existe et fonctionne : `ENCAPSULATION_NON_CONFIRMEE`, côté
-- transport, bloque déjà l'envoi avec un motif lisible plutôt que de partir sur
-- une hypothèse. La même discipline s'applique ici.
--
-- L'export manuel et le transport simulé ne sont pas concernés : le premier ne
-- construit pas de message SMTP, le second n'éprouve que le cycle.
-- ---------------------------------------------------------------------------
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
  p_smtp_headers      jsonb default '{}'::jsonb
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

  select f.* into v_file
  from public.transmission_files f
  join public.transmission_batches b on b.id = f.batch_id
  where f.batch_id = p_batch_id and b.company_id = v_company;
  if not found then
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
