-- =============================================================================
-- 20260918130000_test_technique_cnda
-- Le test technique CNDA « Gestion des messages de service » peut partir, et
-- son message de service 2111 se rattacher au lot.
-- Rollback : supabase/rollback/20260918130000_test_technique_cnda.sql
--
-- CE QUE DEMANDE LE CAHIER (v03.00.00, test technique n° 1)
--
--   « Réaliser une facture. La mettre en lot et en fichier. Modifier le numéro
--     d'émetteur (Type 0 Pos. 6-19) en le remplaçant par XXXXXXXXXXXXXX.
--     Transmettre le flux. Récupérer dans la BAL de l'émetteur le message de
--     service de type 2111 retourné. Fournir la copie écran montrant la
--     récupération de ce message et son intégration dans le logiciel. »
--
-- CE QUI MANQUAIT
--
-- Le fichier altéré existe depuis 20260830180000 (b2_technical_test_file),
-- dérivé à la demande et jamais stocké. Rien ne savait le transmettre, ni
-- consigner qu'il était parti. Or le 2111 se rattache à son lot par le sujet
-- du message aller, cherché dans `transmissions` (classify_return_file) : sans
-- consignation, il arriverait orphelin.
--
-- CE QUE CETTE MIGRATION APPORTE
--
--   · check_technical_test_sendable() — avant la remise, rend les refus que la
--     consignation opposerait : rien ne part qui ne pourrait être consigné,
--     même règle que pour un envoi réel ;
--   · record_technical_test_attempt() — consigne l'envoi du fichier ALTÉRÉ :
--     l'empreinte gardée est celle de ce qui est parti, le sujet celui du
--     message, la clé d'idempotence « test-technique:<compostage> » ;
--   · app.assert_accepted_attempt_recordable() — recopiée de
--     20260918090000_envoi_journalisable_avant_remise, un contrôle en plus en
--     tête : un lot qui a servi au test technique ne repart jamais en envoi
--     réel. Son rang a été présenté au Frontal ; le reste est inchangé.
--
-- LES BORNES
--
-- Recette CNDA seulement : mode test ET agrément TESTCNDA0100. Un lot neuf
-- seulement (préparé, jamais transmis). Un seul test technique accepté par
-- lot. Transport SMTP réel seulement : le test n'a de sens qu'avec le Frontal.
--
-- Migration ADDITIVE : aucune table, aucune colonne, aucune donnée modifiée.
-- =============================================================================

-- Préfixe de la clé d'idempotence qui marque une tentative de test technique.
create or replace function app.technical_test_key_prefix()
returns text
language sql
immutable
set search_path = ''
as $$ select 'test-technique:'::text $$;

revoke all on function app.technical_test_key_prefix() from public, anon;
grant execute on function app.technical_test_key_prefix() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Les refus communs au contrôle et à la consignation.
-- ---------------------------------------------------------------------------
create or replace function app.assert_technical_test_allowed(
  p_company   uuid,
  p_batch_id  uuid,
  p_subject   text
)
returns public.transmission_batches
language plpgsql
set search_path = ''
as $$
declare
  v_comp    public.companies;
  v_batch   public.transmission_batches;
  v_env     record;
  v_subject text := btrim(coalesce(p_subject, ''));
begin
  select c.* into v_comp from public.companies c where c.id = p_company;
  if not (v_comp.b2_test_mode and v_comp.b2_agreement_number = 'TESTCNDA0100') then
    raise exception 'the technical test is a CNDA acceptance test: test mode and TESTCNDA0100 only'
      using errcode = '23514', hint = 'technical_test_cnda_only';
  end if;

  select b.* into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = p_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  if exists (
    select 1 from public.transmissions t
    where t.batch_id = p_batch_id and t.status = 'accepte'
      and t.idempotency_key like app.technical_test_key_prefix() || '%'
  ) then
    raise exception 'this batch has already carried the technical test'
      using errcode = '23505', hint = 'technical_test_already_sent';
  end if;

  if v_batch.status <> 'prepare' or v_batch.sent_at is not null then
    raise exception 'the technical test uses a fresh batch, never transmitted'
      using errcode = '23514', hint = 'technical_test_batch_not_fresh';
  end if;

  -- Le fichier d'origine doit passer son contrôle : seule l'altération voulue
  -- doit distinguer le flux d'un envoi conforme.
  if exists (select 1 from public.b2_file_preflight(p_batch_id) where severity = 'error') then
    raise exception 'the B2 file does not pass its preflight checks'
      using errcode = '23514', hint = 'preflight_failed';
  end if;

  if v_subject !~ '^IR/[0-9]+/[0-9]{19}/[0-9]{5}$' then
    raise exception 'the SMTP subject does not follow the « autres PS » profile: %', v_subject
      using errcode = '22023', hint = 'smtp_subject_malformed';
  end if;
  -- Le sujet est celui de CE lot : numéro émetteur réel, nombre de factures.
  -- C'est l'en-tête du fichier qui porte l'émetteur altéré, pas le message.
  select * into v_env from public.b2_smtp_envelope(p_batch_id);
  if split_part(v_subject, '/', 2) <> v_env.exercice
     or split_part(v_subject, '/', 4) <> lpad(v_env.invoice_count::text, 5, '0') then
    raise exception 'the subject % is not the subject of this batch', v_subject
      using errcode = '23514', hint = 'technical_test_subject_mismatch';
  end if;

  return v_batch;
end
$$;

revoke all on function app.assert_technical_test_allowed(uuid, uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- AVANT la remise.
-- ---------------------------------------------------------------------------
create or replace function public.check_technical_test_sendable(
  p_batch_id     uuid,
  p_smtp_subject text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  perform app.assert_technical_test_allowed(v_company, p_batch_id, p_smtp_subject);
  return true;
end
$$;

comment on function public.check_technical_test_sendable(uuid, text) is
  'Test technique CNDA : appelée AVANT la remise du fichier altéré, lève le refus qu''opposerait record_technical_test_attempt. Rien ne part qui ne pourrait être consigné.';

revoke all on function public.check_technical_test_sendable(uuid, text) from public, anon;
grant execute on function public.check_technical_test_sendable(uuid, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- APRÈS la remise : la consignation.
-- ---------------------------------------------------------------------------
create or replace function public.record_technical_test_attempt(
  p_batch_id          uuid,
  p_status            public.transmission_attempt_status,
  p_remote_message_id text default '',
  p_error_code        text default '',
  p_error_message     text default '',
  p_smtp_subject      text default '',
  p_smtp_headers      jsonb default '{}'::jsonb
)
returns public.transmissions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_subject text := btrim(coalesce(p_smtp_subject, ''));
  v_compost text;
  v_key     text;
  v_tech    record;
  v_orig    public.transmission_files;
  v_next    integer;
  v_row     public.transmissions;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  v_compost := split_part(v_subject, '/', 3);
  v_key := app.technical_test_key_prefix() || v_compost;

  -- IDEMPOTENCE : la même consignation rejouée rend la même tentative.
  select * into v_row from public.transmissions t
  where t.batch_id = p_batch_id and t.idempotency_key = v_key and v_compost <> '';
  if found then
    return v_row;
  end if;

  perform app.assert_technical_test_allowed(v_company, p_batch_id, v_subject);

  -- Ce qui est parti : le fichier altéré, recalculé ici. Son empreinte n'est
  -- PAS celle du fichier du lot — c'est ce qui laisse intacte la garantie
  -- « l'empreinte conservée est celle qui est partie ».
  select * into v_tech from public.b2_technical_test_file(p_batch_id);
  v_orig := app.transmission_file_of_batch(v_company, p_batch_id);

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, error_code, error_message, idempotency_key,
    compostage, smtp_subject, smtp_headers, completed_at
  )
  values (
    v_company, p_batch_id, 'smtp_cnda', v_next, p_status,
    encode(extensions.digest(v_tech.content, 'sha256'), 'hex'),
    coalesce(p_remote_message_id, ''), coalesce(p_error_code, ''),
    coalesce(p_error_message, ''), v_key,
    v_compost, v_subject,
    coalesce(p_smtp_headers, '{}'::jsonb) || jsonb_build_object(
      'test_technique', jsonb_build_object(
        'consigne', 'Type 000, positions 6 à 19 : numéro émetteur remplacé par XXXXXXXXXXXXXX',
        'emetteur_reel', v_tech.altered_from,
        'emetteur_transmis', repeat('X', 14),
        'fichier_du_lot_sha256', v_orig.sha256)),
    now()
  )
  returning * into v_row;

  -- Le flux est parti : le lot est transmis, et ne repartira pas.
  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

comment on function public.record_technical_test_attempt(uuid, public.transmission_attempt_status, text, text, text, text, jsonb) is
  'Test technique CNDA : consigne l''envoi du fichier à émetteur altéré, sous son sujet — c''est par lui que le message de service 2111 se rattache au lot. L''empreinte gardée est celle du fichier altéré.';

revoke all on function public.record_technical_test_attempt(uuid, public.transmission_attempt_status, text, text, text, text, jsonb) from public, anon;
grant execute on function public.record_technical_test_attempt(uuid, public.transmission_attempt_status, text, text, text, text, jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Un lot du test technique ne repart jamais en envoi réel.
--
-- Recopiée de 20260918090000_envoi_journalisable_avant_remise ; seul le
-- premier contrôle est ajouté.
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
  -- LE LOT DU TEST TECHNIQUE. Son rang a été présenté au Frontal, avec un
  -- émetteur volontairement faux : il ne repart jamais en envoi réel, même
  -- avec son fichier authentique, dont l'empreinte diffère de celle consignée.
  if exists (
    select 1 from public.transmissions t
    where t.batch_id = p_batch_id
      and t.status = 'accepte'
      and t.idempotency_key like app.technical_test_key_prefix() || '%'
  ) then
    raise exception 'this batch carried the technical test: it is never transmitted for real'
      using errcode = '23505', hint = 'technical_test_batch';
  end if;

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
  'Contrôles d''une tentative acceptée : lot du test technique jamais retransmis, anti-doublon, contrôle avant envoi, sujet SMTP, identifiant de chiffrement GIE (dont sont dispensés les seuls flux non chiffrés de recette CNDA). Appliquée par record_transmission_attempt, consultée par check_transmission_recordable avant la remise.';
