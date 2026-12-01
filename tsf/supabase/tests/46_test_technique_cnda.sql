\echo '-- 46 : le test technique CNDA part, se consigne, et son 2111 se rattache au lot'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le cahier demande de transmettre un fichier dont le numéro émetteur (type
-- 000, positions 6-19) est remplacé par XXXXXXXXXXXXXX, puis de montrer le
-- message de service 2111 récupéré et intégré. Ce fichier éprouve :
--   · le contrôle avant remise et ses refus ;
--   · la consignation : empreinte du fichier ALTÉRÉ, sujet du message, lot
--     passé à « envoyé », idempotence ;
--   · le verrou : le lot du test ne repart jamais en envoi réel ;
--   · le rattachement du 2111 au lot, par le sujet du message aller.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_inv    public.invoices;
  v_bat    public.transmission_batches;
  v_file   public.transmission_files;
  v_env    record;
  v_tech   record;
  v_try    public.transmissions;
  v_again  public.transmissions;
  v_ret    public.return_files;
  v_sujet  text;
begin
  v_inv := public.cnda_prepare_case('01', 'Suite 46 — test technique');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  v_file := public.build_b2_file(v_bat.id);
  select * into v_env from public.b2_smtp_envelope(v_bat.id);
  select * into v_tech from public.b2_technical_test_file(v_bat.id);
  v_sujet := v_env.subject;

  assert substring(split_part(v_tech.content, E'\n', 1) from 6 for 14) = 'XXXXXXXXXXXXXX',
    'Le fichier du test porte XXXXXXXXXXXXXX en positions 6 à 19 du type 000.';

  -- === AVANT LA REMISE ====================================================
  assert public.check_technical_test_sendable(v_bat.id, v_sujet),
    'Un lot neuf de recette CNDA doit pouvoir porter le test technique.';
  assert test.raises(format($q$select public.check_technical_test_sendable('%s', '%s')$q$,
                            v_bat.id, replace(v_sujet, '/00001', '/00002')),
                     'technical_test_subject_mismatch'),
    'Le sujet doit être celui du lot : même nombre de factures.';
  assert test.raises(format($q$select public.check_technical_test_sendable('%s', 'IR/1/2')$q$, v_bat.id),
                     'smtp_subject_malformed'),
    'Un sujet hors profil « autres PS » est refusé.';

  -- === LA CONSIGNATION ====================================================
  v_try := public.record_technical_test_attempt(
    v_bat.id, 'accepte', '250 2.0.0 Ok: queued as T46', '', '', v_sujet,
    jsonb_build_object('Subject', v_sujet));
  assert v_try.status = 'accepte' and v_try.transport = 'smtp_cnda' and v_try.smtp_subject = v_sujet,
    'La tentative est consignée sous le sujet du message.';
  assert v_try.content_sha256 = encode(extensions.digest(v_tech.content, 'sha256'), 'hex')
     and v_try.content_sha256 <> v_file.sha256,
    'L''empreinte consignée est celle du fichier ALTÉRÉ, pas celle du fichier du lot.';
  assert v_try.smtp_headers -> 'test_technique' ->> 'emetteur_transmis' = 'XXXXXXXXXXXXXX'
     and v_try.smtp_headers -> 'test_technique' ->> 'fichier_du_lot_sha256' = v_file.sha256,
    'La tentative garde ce qui a été altéré, et l''empreinte du fichier d''origine.';
  assert (select status = 'envoye' and sent_at is not null from public.transmission_batches where id = v_bat.id),
    'Le lot du test est transmis.';

  v_again := public.record_technical_test_attempt(
    v_bat.id, 'accepte', '250 2.0.0 Ok: queued as T46', '', '', v_sujet);
  assert v_again.id = v_try.id, 'Rejouée, la même consignation rend la même tentative.';

  -- === LE VERROU ==========================================================
  assert test.raises(format($q$select public.check_technical_test_sendable('%s', '%s')$q$,
                            v_bat.id, replace(v_sujet, split_part(v_sujet, '/', 3), '2026091800000046046')),
                     'technical_test_already_sent'),
    'Un second test technique sur le même lot est refusé.';
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '%s', false)$q$,
                            v_bat.id, v_sujet), 'technical_test_batch'),
    'Le lot du test ne repart jamais en envoi réel, même avec son fichier authentique.';
  assert test.raises(format($q$select public.record_transmission_attempt('%s', 'smtp_cnda', 'accepte', '250', '', '', '', '%s')$q$,
                            v_bat.id, v_sujet), 'technical_test_batch'),
    'Aucune consignation d''envoi réel ne passe sur le lot du test.';

  -- === LE 2111 SE RATTACHE AU LOT =========================================
  v_ret := public.import_return_file(
    'service.txt', 'MESSAGE DE SERVICE — NUMERO EMETTEUR NON NUMERIQUE', null, '', v_sujet,
    jsonb_build_object('Content-Description', 'SERVICE/IRISTEST/B2',
                       'Subject', 'IR/00000992521013/0000000000000000000/2111'));
  assert v_ret.batch_id = v_bat.id and v_ret.kind = 'message_service' and v_ret.reference = '2111',
    format('Le 2111 doit être un message de service rattaché au lot du test : lot %s, nature %s, référence %s.',
           v_ret.batch_id, v_ret.kind, v_ret.reference);
  assert v_ret.invoice_id = v_inv.id, 'Le retour se rattache aussi à la facture du lot.';
end
$$;

-- Un lot déjà transmis pour de bon ne porte pas le test technique.
do $$
declare
  v_inv public.invoices;
  v_bat public.transmission_batches;
  v_env record;
begin
  v_inv := public.cnda_prepare_case('03', 'Suite 46 — lot déjà transmis');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  perform public.build_b2_file(v_bat.id);
  select * into v_env from public.b2_smtp_envelope(v_bat.id);
  perform public.record_transmission_attempt(v_bat.id, 'smtp_cnda', 'accepte', '250', '', '', '', v_env.subject);
  assert test.raises(format($q$select public.check_technical_test_sendable('%s', '%s')$q$, v_bat.id, v_env.subject),
                     'technical_test_batch_not_fresh'),
    'Un lot déjà transmis ne sert pas au test technique.';
end
$$;

-- Hors recette CNDA, le test technique n'existe pas.
do $$ begin perform set_config('t46.societe', app.current_company_id()::text, true); end $$;
reset role;
update public.companies set b2_agreement_number = 'AGR000000001'
 where id = current_setting('t46.societe')::uuid;
set local role authenticated;

do $$
begin
  assert test.raises(format($q$select public.check_technical_test_sendable('%s', 'IR/1/2/00001')$q$, gen_random_uuid()),
                     'technical_test_cnda_only'),
    'Hors agrément TESTCNDA0100, le test technique est refusé avant tout autre contrôle.';
end
$$;

reset role;
rollback;

\echo '   ok'
