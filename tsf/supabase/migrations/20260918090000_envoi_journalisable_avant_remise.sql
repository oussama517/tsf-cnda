-- =============================================================================
-- Un envoi ne part que si la base pourra le consigner — et un envoi parti sans
-- trace se reconstitue sur preuve.
--
-- L'INCIDENT
--
-- Le 18/09/2026 à 07:34:58 UTC, le lot LOT-2026-001 de la société de test CNDA
-- a été remis au relais SMTP, qui l'a accepté. `record_transmission_attempt` a
-- ensuite refusé de le consigner : `encryption_id_unassigned`. La fonction de
-- transport a levé l'erreur et perdu le reçu ; la base dit le lot « jamais
-- transmis ».
--
-- Deux causes, deux corrections :
--
--   1. LA GARDE VISAIT TOUT ENVOI SMTP, CHIFFRÉ OU NON. ETS-DT-001 § 4.1.6.1
--      exige l'identifiant du logiciel de chiffrement dans l'en-tête
--      `X-SV_CHIFFREMENT` — un en-tête qui n'a pas d'objet quand rien n'est
--      chiffré. Le volet technique CNDA Taxi rev2 § 1.2.5 dispense les flux
--      taxis en Iris B2 du chiffrement : un tel flux, en recette CNDA, ne porte
--      ni chiffrement ni identifiant. La dispense est étroite — flux NON
--      chiffré, société en mode test, agrément générique TESTCNDA0100 — et ne
--      touche ni un flux chiffré, ni une société de production.
--
--   2. LA GARDE NE PARLAIT QU'APRÈS LA REMISE. Les contrôles d'une tentative
--      acceptée vivent désormais dans une seule fonction, que la base applique
--      en consignant ET que le transport interroge AVANT de remettre le
--      message : `check_transmission_recordable`. Ce qui serait refusé après
--      coup l'est avant, et rien ne part.
--
-- Enfin, `reconcile_transmission_attempt` consigne un envoi parti sans trace, à
-- partir du sujet que citent les retours reçus — avis de remise, message de
-- service. Réservée aux sociétés en mode test : en production, la correction 2
-- rend l'incident impossible.
--
-- Migration additive : quatre fonctions nouvelles, une réécrite à l'identique
-- hors de la garde corrigée. Aucune table, aucune donnée touchée.
-- Retour arrière : supabase/rollback/20260918090000_envoi_journalisable_avant_remise.sql
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Le fichier d'un lot, qu'il en soit l'ancre ou l'un des lots portés. Sur un
-- fichier groupé, seul le premier lot figure dans `transmission_files.batch_id`.
-- ---------------------------------------------------------------------------
create or replace function app.transmission_file_of_batch(p_company uuid, p_batch_id uuid)
returns public.transmission_files
language plpgsql
stable
set search_path = ''
as $$
declare
  v_file public.transmission_files;
begin
  select f.* into v_file
  from public.transmission_files f
  join public.transmission_file_batches fb on fb.file_id = f.id
  where fb.batch_id = p_batch_id and fb.company_id = p_company;
  if not found then
    select f.* into v_file
    from public.transmission_files f
    join public.transmission_batches b on b.id = f.batch_id
    where f.batch_id = p_batch_id and b.company_id = p_company;
  end if;
  if v_file.id is null then
    raise exception 'no B2 file has been produced for this batch'
      using errcode = 'P0002', hint = 'b2_file_missing';
  end if;
  return v_file;
end
$$;

revoke all on function app.transmission_file_of_batch(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Ce qu'une tentative ACCEPTÉE doit satisfaire. Une seule définition, que la
-- consignation applique et que le transport consulte avant de remettre.
-- ---------------------------------------------------------------------------
create or replace function app.assert_accepted_attempt_recordable(
  p_company     uuid,
  p_batch_id    uuid,
  p_file_sha256 text,
  p_transport   public.transmission_transport,
  p_subject     text,
  p_encrypted   boolean
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_blocking integer;
  v_company  public.companies;
begin
  -- ANTI-DOUBLON : le Frontal ne doit pas recevoir deux fois le même lot, et
  -- son rang ne peut pas resservir avant 160 jours. Une reprise passe par
  -- `repackage_batch()`, qui fabrique un lot neuf.
  if exists (
    select 1 from public.transmissions t
    where t.batch_id = p_batch_id
      and t.status = 'accepte'
      and t.content_sha256 = p_file_sha256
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
  if p_transport = 'smtp_cnda' and btrim(coalesce(p_subject, '')) = '' then
    raise exception 'a real transmission must carry its SMTP subject'
      using errcode = '23514', hint = 'smtp_subject_required';
  end if;

  -- ETS-DT-001 § 4.1.6.1 : « L'identifiant du logiciel de chiffrement doit
  -- figurer dans l'en-tête SMTP ». Il est attribué par le GIE à l'issue des
  -- tests (§ 6.3.1.1). Tant qu'il ne l'est pas, un envoi chiffré partirait sans
  -- lui — et rien n'empêcherait qu'une valeur plausible soit saisie un soir de
  -- campagne pour « débloquer » un test, puis parte en production.
  --
  -- Un flux NON chiffré ne porte pas cet en-tête. En recette CNDA — mode test,
  -- agrément générique TESTCNDA0100 —, le volet technique Taxi rev2 § 1.2.5 le
  -- dispense de chiffrement : il n'y a alors aucun identifiant à exiger.
  select c.* into v_company from public.companies c where c.id = p_company;
  if p_transport = 'smtp_cnda'
     and v_company.gie_encryption_software_id = ''
     and not (
       not p_encrypted
       and v_company.b2_test_mode
       and v_company.b2_agreement_number = 'TESTCNDA0100'
     ) then
    raise exception 'the GIE encryption software identifier has not been assigned yet'
      using errcode = '23514', hint = 'encryption_id_unassigned';
  end if;
end
$$;

revoke all on function app.assert_accepted_attempt_recordable(uuid, uuid, text, public.transmission_transport, text, boolean)
  from public, anon, authenticated;

comment on function app.assert_accepted_attempt_recordable(uuid, uuid, text, public.transmission_transport, text, boolean) is
  'Contrôles d''une tentative acceptée : anti-doublon, contrôle avant envoi, sujet SMTP, identifiant de chiffrement GIE (dont sont dispensés les seuls flux non chiffrés de recette CNDA). Appliquée par record_transmission_attempt, consultée par check_transmission_recordable avant la remise.';

-- ---------------------------------------------------------------------------
-- La consignation, inchangée hors de la garde ci-dessus : même signature, mêmes
-- refus, même idempotence. Un flux est chiffré quand un certificat a servi.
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

  v_file := app.transmission_file_of_batch(v_company, p_batch_id);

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
    perform app.assert_accepted_attempt_recordable(
      v_company, p_batch_id, v_file.sha256, p_transport, v_subject,
      btrim(coalesce(p_certificate_fingerprint, '')) <> '');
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
-- AVANT la remise : la consignation d'une tentative acceptée passerait-elle ?
-- Rend vrai, ou lève exactement le refus qu'opposerait la consignation.
-- ---------------------------------------------------------------------------
create or replace function public.check_transmission_recordable(
  p_batch_id     uuid,
  p_transport    public.transmission_transport,
  p_smtp_subject text,
  p_encrypted    boolean
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_file    public.transmission_files;
  v_subject text := btrim(coalesce(p_smtp_subject, ''));
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if p_encrypted is null then
    raise exception 'say whether the flow is encrypted: the encryption identifier depends on it'
      using errcode = '22023', hint = 'encryption_unspecified';
  end if;

  v_file := app.transmission_file_of_batch(v_company, p_batch_id);

  if v_subject <> '' and v_subject !~ '^IR/[0-9]+/[0-9]{19}/[0-9]{5}$' then
    raise exception 'the SMTP subject does not follow the « autres PS » profile: %', v_subject
      using errcode = '22023', hint = 'smtp_subject_malformed';
  end if;

  perform app.assert_accepted_attempt_recordable(
    v_company, p_batch_id, v_file.sha256, p_transport, v_subject, p_encrypted);
  return true;
end
$$;

revoke all on function public.check_transmission_recordable(uuid, public.transmission_transport, text, boolean) from public, anon;
grant execute on function public.check_transmission_recordable(uuid, public.transmission_transport, text, boolean) to authenticated, service_role;

comment on function public.check_transmission_recordable(uuid, public.transmission_transport, text, boolean) is
  'Appelée par le transport AVANT de remettre un lot : lève le refus qu''opposerait record_transmission_attempt à une tentative acceptée. Ce qui ne pourrait pas être consigné ne part pas.';

-- ---------------------------------------------------------------------------
-- APRÈS COUP : consigner un envoi parti sans trace.
--
-- Le sujet vient des retours reçus, qui le citent — l'avis de remise reprend
-- les en-têtes du message (RET=HDRS), le message de service son sujet en
-- In-Reply-To (RG_PR601). La fonction ne l'invente pas, elle le vérifie :
-- numéro émetteur et nombre de factures de CE lot, compostage daté entre la
-- production du fichier et maintenant. L'heure consignée est celle du
-- compostage, tiré à la seconde près juste avant la remise.
--
-- `p_evidence` décrit les retours qui citent le sujet (identifiant distant,
-- date, expéditeur, empreinte du brut) : c'est la provenance de la
-- reconstitution, gardée dans `smtp_headers`. Aucune valeur de l'envoi n'est
-- recopiée d'ailleurs que du sujet.
-- ---------------------------------------------------------------------------
create or replace function public.reconcile_transmission_attempt(
  p_batch_id          uuid,
  p_smtp_subject      text,
  p_evidence          jsonb,
  p_remote_message_id text default ''
)
returns public.transmissions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_comp     public.companies;
  v_batch    public.transmission_batches;
  v_file     public.transmission_files;
  v_subject  text := btrim(coalesce(p_smtp_subject, ''));
  v_env      record;
  v_compost  text;
  v_sent     timestamptz;
  v_key      text;
  v_next     integer;
  v_row      public.transmissions;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select c.* into v_comp from public.companies c where c.id = v_company;
  if not v_comp.b2_test_mode then
    raise exception 'a transmission is reconstituted only in test mode'
      using errcode = '42501', hint = 'reconcile_test_mode_only';
  end if;

  select b.* into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;
  v_file := app.transmission_file_of_batch(v_company, p_batch_id);

  if v_subject !~ '^IR/[0-9]+/[0-9]{19}/[0-9]{5}$' then
    raise exception 'the SMTP subject does not follow the « autres PS » profile: %', v_subject
      using errcode = '22023', hint = 'smtp_subject_malformed';
  end if;
  v_compost := split_part(v_subject, '/', 3);
  v_key := 'reconstitution:' || v_compost;

  -- IDEMPOTENCE : la même reconstitution rejouée rend la même tentative.
  select * into v_row from public.transmissions t
  where t.batch_id = p_batch_id and t.idempotency_key = v_key;
  if found then
    return v_row;
  end if;

  if jsonb_typeof(p_evidence) is distinct from 'array' or jsonb_array_length(p_evidence) = 0 then
    raise exception 'a reconstitution needs the returns that cite the subject'
      using errcode = '23514', hint = 'reconcile_evidence_missing';
  end if;

  -- Le sujet doit être celui de CE lot, compostage à part.
  select * into v_env from public.b2_smtp_envelope(p_batch_id);
  if split_part(v_subject, '/', 2) <> v_env.exercice
     or split_part(v_subject, '/', 4) <> lpad(v_env.invoice_count::text, 5, '0') then
    raise exception 'the subject % is not the subject of this batch', v_subject
      using errcode = '23514', hint = 'reconcile_subject_mismatch';
  end if;

  v_sent := make_timestamptz(
    substr(v_compost, 1, 4)::int, substr(v_compost, 5, 2)::int, substr(v_compost, 7, 2)::int,
    substr(v_compost, 9, 2)::int, substr(v_compost, 11, 2)::int, substr(v_compost, 13, 2)::int,
    'UTC');
  if v_sent < date_trunc('second', v_file.created_at) or v_sent > now() then
    raise exception 'the compostage % is not dated between the production of the file and now', v_compost
      using errcode = '23514', hint = 'reconcile_compostage_out_of_range';
  end if;

  -- Un flux reconstitué en recette CNDA est un flux non chiffré : aucun
  -- certificat n'a été consigné, et la dispense ne vaut que pour lui.
  perform app.assert_accepted_attempt_recordable(
    v_company, p_batch_id, v_file.sha256, 'smtp_cnda', v_subject, false);

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, idempotency_key, compostage, smtp_subject, smtp_headers,
    completed_at
  )
  values (
    v_company, p_batch_id, 'smtp_cnda', v_next, 'accepte', v_file.sha256,
    coalesce(p_remote_message_id, ''), v_key, v_compost, v_subject,
    jsonb_build_object(
      'Subject', v_subject,
      'reconstitution', jsonb_build_object(
        'motif', 'remise SMTP acceptée, consignation refusée au moment de l''envoi',
        'reconstituee_le', now(),
        'preuves', p_evidence)),
    v_sent
  )
  returning * into v_row;

  perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  -- L'envoi date du compostage, pas de sa reconstitution.
  update public.transmission_batches b set sent_at = v_sent where b.id = p_batch_id;

  return v_row;
end
$$;

revoke all on function public.reconcile_transmission_attempt(uuid, text, jsonb, text) from public, anon;
grant execute on function public.reconcile_transmission_attempt(uuid, text, jsonb, text) to authenticated, service_role;

comment on function public.reconcile_transmission_attempt(uuid, text, jsonb, text) is
  'Consigne, en mode test seulement, un envoi accepté par le relais SMTP mais resté sans trace. Le sujet vient des retours qui le citent ; il doit être celui du lot ; l''heure consignée est celle de son compostage.';
