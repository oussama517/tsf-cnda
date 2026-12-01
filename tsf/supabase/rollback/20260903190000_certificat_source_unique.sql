-- =============================================================================
-- Rollback de 20260903190000_certificat_source_unique.
--
-- Rend au journal sa signature d'avant et à l'écran d'état son comptage de
-- lignes. Le sélecteur et les chargeurs disparaissent.
--
-- LES DONNÉES SONT CONSERVÉES. Les certificats déposés, les listes de
-- révocation et les révocations constatées restent en table : les effacer
-- perdrait ce qui a été téléchargé du GIE, et la colonne `revoked` retirée par
-- la migration n'est pas rétablie — la remettre supposerait de deviner sa
-- valeur pour chaque ligne.
--
-- Ce retour arrière ROUVRE la divergence : l'écran d'état compterait à nouveau
-- des lignes pendant que le transport lirait ailleurs. Il n'existe que pour
-- dénouer une migration.
-- =============================================================================

drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status,
  text, text, text, text, text, text, jsonb, text, text, text, text, text);
drop function if exists public.certificat_de_chiffrement(text);
drop function if exists public.revoquer_certificat_hors_liste(uuid, text, text);
drop function if exists public.import_gie_revocation_list(text, text, timestamptz, timestamptz, text[], text);
drop function if exists public.import_gie_certificate(text, text, text, text, text, text, timestamptz, timestamptz, text);
drop function if exists app.certificat_chiffrement_actif(text);

drop trigger if exists gie_certificates_immutable on public.gie_certificates;
drop trigger if exists gie_revocation_lists_frozen on public.gie_revocation_lists;
drop trigger if exists gie_certificate_revocations_frozen on public.gie_certificate_revocations;
drop function if exists app.forbid_certificate_mutation();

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

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb) to authenticated, service_role;

-- L'écran d'état retrouve son comptage. Il ne montrera plus le certificat que
-- le transport emploie : c'est exactement le défaut que la migration corrigeait.
alter table public.gie_certificates add column if not exists revoked boolean not null default false;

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
