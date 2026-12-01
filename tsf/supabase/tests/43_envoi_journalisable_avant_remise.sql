\echo '-- 43 : un envoi ne part que s''il pourra être consigné, et se reconstitue sur preuve'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le 18/09/2026, le lot LOT-2026-001 de la société de test CNDA a été accepté
-- par le relais SMTP, puis refusé à la consignation (encryption_id_unassigned) :
-- un flux Taxi en clair, dispensé de chiffrement, se voyait réclamer
-- l'identifiant d'un logiciel de chiffrement. La base le dit depuis « jamais
-- transmis ».
--
-- Ce fichier éprouve :
--   · la dispense, et ses bornes — flux NON chiffré, mode test, TESTCNDA0100 ;
--   · le contrôle AVANT remise, qui rend le refus que rendrait la consignation ;
--   · la reconstitution : ses refus, puis une reconstitution réussie, datée de
--     son compostage, idempotente, et qui ferme la porte à un second envoi.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp  public.companies;
  v_inv   public.invoices;
  v_bat   public.transmission_batches;
  v_env   record;
  v_try   public.transmissions;
begin
  select * into v_comp from public.companies where id = app.current_company_id();
  assert v_comp.b2_test_mode and v_comp.b2_agreement_number = 'TESTCNDA0100'
     and v_comp.gie_encryption_software_id = '',
    'Le jeu de démonstration est une recette CNDA : mode test, TESTCNDA0100, aucun identifiant de chiffrement.';

  -- Deux lots : l'un part normalement, l'autre sera reconstitué.
  foreach v_inv in array array[
    public.cnda_prepare_case('03', 'Suite 43 — envoi consigné'),
    public.cnda_prepare_case('03', 'Suite 43 — envoi reconstitué')]
  loop
    perform public.transition_invoice(v_inv.id, 'a_facturer');
    v_bat := public.create_transmission_batch(array[v_inv.id]);
    perform public.build_b2_file(v_bat.id);
    assert not exists (select 1 from public.b2_file_preflight(v_bat.id) where severity = 'error'),
      'Le fichier du lot doit passer son contrôle avant envoi : sinon ce test éprouverait autre chose.';
    perform set_config('t43.lots', concat_ws(',', nullif(current_setting('t43.lots', true), ''), v_bat.id::text), true);
  end loop;

  select * into v_bat from public.transmission_batches b
   where b.id = split_part(current_setting('t43.lots'), ',', 1)::uuid;
  select * into v_env from public.b2_smtp_envelope(v_bat.id);

  -- === AVANT LA REMISE ====================================================

  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '%s', true)$q$,
                            v_bat.id, v_env.subject), 'encryption_id_unassigned'),
    'Un flux CHIFFRÉ sans identifiant de chiffrement doit être refusé avant de partir.';
  assert public.check_transmission_recordable(v_bat.id, 'smtp_cnda', v_env.subject, false),
    'Un flux en clair de recette CNDA doit pouvoir partir : le volet technique Taxi § 1.2.5 le dispense de chiffrement.';
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '%s', null)$q$,
                            v_bat.id, v_env.subject), 'encryption_unspecified'),
    'Sans dire si le flux est chiffré, le contrôle ne peut pas trancher : il refuse.';
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '', false)$q$,
                            v_bat.id), 'smtp_subject_required'),
    'Un envoi réel sans sujet est refusé avant de partir, comme il le serait à la consignation.';
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', 'IR/1/2/3', false)$q$,
                            v_bat.id), 'smtp_subject_malformed'),
    'Un sujet hors du profil « autres PS » est refusé avant de partir.';

  -- === LA CONSIGNATION SUIT LE MÊME CONTRÔLE ==============================

  assert test.raises(format($q$select public.record_transmission_attempt(
      '%s', 'smtp_cnda', 'accepte', '250 ok', '', '', 'cle-43-chiffre', '%s',
      p_certificate_fingerprint => 'empreinte-43')$q$, v_bat.id, v_env.subject),
    'encryption_id_unassigned'),
    'Un certificat a servi : le flux était chiffré, l''identifiant reste exigé.';

  v_try := public.record_transmission_attempt(
    v_bat.id, 'smtp_cnda', 'accepte', '250 2.0.0 Ok: queued as T43', '', '', 'cle-43-clair', v_env.subject);
  assert v_try.status = 'accepte' and v_try.certificate_fingerprint = '',
    'Un flux en clair de recette CNDA doit être consigné — c''est l''incident du 18/09/2026.';
  assert (select status from public.transmission_batches where id = v_bat.id) = 'envoye',
    'Le lot suit sa tentative acceptée.';
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '%s', false)$q$,
                            v_bat.id, v_env.subject), 'already_transmitted'),
    'Un lot déjà transmis est refusé avant de repartir.';
end
$$;

-- === LES BORNES DE LA DISPENSE ============================================
-- Un agrément de production sur une société restée en mode test : le fichier
-- porte toujours TESTCNDA0100, son contrôle passe, et seule la dispense est
-- éprouvée. Elle ne s'applique plus.
reset role;
update public.companies set b2_agreement_number = 'AGR000000001'
 where id = (select company_id from public.transmission_batches
             where id = split_part(current_setting('t43.lots'), ',', 2)::uuid);
set local role authenticated;

do $$
declare
  v_bat uuid := split_part(current_setting('t43.lots'), ',', 2)::uuid;
  v_env record;
begin
  select * into v_env from public.b2_smtp_envelope(v_bat);
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '%s', false)$q$,
                            v_bat, v_env.subject), 'encryption_id_unassigned'),
    'Hors de la recette CNDA, même un flux en clair réclame l''identifiant de chiffrement.';
end
$$;

reset role;
update public.companies set b2_agreement_number = 'TESTCNDA0100'
 where id = (select company_id from public.transmission_batches
             where id = split_part(current_setting('t43.lots'), ',', 2)::uuid);
set local role authenticated;

-- === LA RECONSTITUTION ====================================================
do $$
declare
  v_bat     uuid := split_part(current_setting('t43.lots'), ',', 2)::uuid;
  v_env     record;
  v_preuve  jsonb := '[{"remoteId": "uidl-43", "Date": "Fri, 18 Sep 2026 07:35:10 +0000", "sha256": "00"}]';
  v_compost text := to_char(now() at time zone 'UTC', 'YYYYMMDDHH24MISS') || '43043';
  v_sujet   text;
  v_try     public.transmissions;
  v_again   public.transmissions;
begin
  select * into v_env from public.b2_smtp_envelope(v_bat);
  v_sujet := format('IR/%s/%s/%s', v_env.exercice, v_compost, lpad(v_env.invoice_count::text, 5, '0'));

  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', '%s', '[]')$q$, v_bat, v_sujet),
                     'reconcile_evidence_missing'),
    'Sans retour qui cite le sujet, rien ne se reconstitue.';
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', 'IR/42', '%s')$q$, v_bat, v_preuve),
                     'smtp_subject_malformed'),
    'Un sujet hors profil est refusé.';
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', '%s', '%s')$q$,
                            v_bat, format('IR/%s/%s/%s', '00000000000001', v_compost, '00001'), v_preuve),
                     'reconcile_subject_mismatch'),
    'Le sujet d''un autre émetteur n''est pas celui de ce lot.';
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', '%s', '%s')$q$,
                            v_bat, format('IR/%s/%s/%s', v_env.exercice, v_compost, '00002'), v_preuve),
                     'reconcile_subject_mismatch'),
    'Le nombre de factures du sujet doit être celui du lot.';
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', '%s', '%s')$q$,
                            v_bat, format('IR/%s/%s/00001', v_env.exercice, '2020010100000000000'), v_preuve),
                     'reconcile_compostage_out_of_range'),
    'Un compostage antérieur au fichier ne peut pas être le sien.';
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', '%s', '%s')$q$,
                            v_bat, format('IR/%s/%s/00001', v_env.exercice, '2999010100000000000'), v_preuve),
                     'reconcile_compostage_out_of_range'),
    'Un compostage daté du futur est refusé.';

  v_try := public.reconcile_transmission_attempt(v_bat, v_sujet, v_preuve, '250 2.0.0 Ok: queued as R43');
  assert v_try.status = 'accepte' and v_try.transport = 'smtp_cnda' and v_try.smtp_subject = v_sujet
     and v_try.compostage = v_compost and v_try.certificate_fingerprint = '',
    'La reconstitution consigne un envoi SMTP accepté, en clair, sous le sujet cité.';
  assert v_try.completed_at = date_trunc('second', now()),
    format('L''envoi date de son compostage (%s), pas de sa reconstitution : consigné %s.',
           date_trunc('second', now()), v_try.completed_at);
  assert v_try.smtp_headers -> 'reconstitution' -> 'preuves' = v_preuve,
    'La provenance — les retours qui citent le sujet — est gardée avec la tentative.';
  assert (select status = 'envoye' and sent_at = v_try.completed_at
            from public.transmission_batches where id = v_bat),
    'Le lot passe à « envoyé », à l''heure du compostage.';

  v_again := public.reconcile_transmission_attempt(v_bat, v_sujet, v_preuve);
  assert v_again.id = v_try.id,
    'Rejouée, la même reconstitution rend la même tentative.';
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', '%s', '%s')$q$,
                            v_bat, replace(v_sujet, '43043', '43044'), v_preuve),
                     'already_transmitted'),
    'Un second compostage pour un lot déjà transmis est refusé.';
  assert test.raises(format($q$select public.check_transmission_recordable('%s', 'smtp_cnda', '%s', false)$q$,
                            v_bat, v_env.subject), 'already_transmitted'),
    'Un lot reconstitué ne repart pas.';
end
$$;

-- Hors du mode test, la reconstitution n'existe pas.
reset role;
update public.companies set b2_test_mode = false
 where id = (select company_id from public.transmission_batches
             where id = split_part(current_setting('t43.lots'), ',', 2)::uuid);
set local role authenticated;

do $$
begin
  assert test.raises(format($q$select public.reconcile_transmission_attempt('%s', 'IR/1/2/00001', '[{}]')$q$,
                            split_part(current_setting('t43.lots'), ',', 2)),
                     'reconcile_test_mode_only'),
    'En production, un envoi ne se reconstitue pas : le contrôle avant remise rend l''incident impossible.';
end
$$;

reset role;
rollback;

\echo '   ok'
