\echo '-- 27 : cycle complet de télétransmission, sur transport simulé'

-- ---------------------------------------------------------------------------
-- CE QUE CE TEST DÉMONTRE
--
-- Que la chaîne entière fonctionne SANS l'accès GIE :
--
--   B2 → envoi → journal → retour → classement → rattachement → statut
--
-- Le transport simulé ne contourne rien. Il appelle les mêmes fonctions que le
-- transport réel ; seul le contenu du réseau est fabriqué. Le jour où le GIE
-- répond, ce test continuera de passer : c'est la couche qui parle au réseau
-- qui change, pas celle-ci.
--
-- TODO_GIE_VALIDATION — la FORME des retours simulés est vraisemblable, pas
-- officielle. Ce qui est éprouvé ici est le cycle, jamais la structure exacte
-- des fichiers, qu'ETS-DT-003 seul décrira.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp uuid;
  v_lots uuid[] := '{}';
  v_inv  public.invoices;
  v_bat  uuid;
  v_try  public.transmissions;
  v_ret  public.return_files;
  v_ret2 public.return_files;
  r      record;
  v_cas  text;
  i      integer := 0;
begin
  select id into v_comp from public.companies limit 1;

  -- Quatre cas de la bibliothèque, un lot chacun : « une facture, un lot, un
  -- fichier », comme le demandent les consignes du plan de tests.
  foreach v_cas in array array['03', '04', '05', '06'] loop
    i := i + 1;
    v_inv := public.cnda_prepare_case(v_cas);
    v_bat := gen_random_uuid();
    insert into public.transmission_batches (id, company_id, number, status)
    values (v_bat, v_comp, 'LOT-2026-' || lpad((900 + i)::text, 3, '0'), 'prepare');
    insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
    values (v_bat, v_inv.id, v_comp, 'prepare');
    perform public.build_b2_file(v_bat);
    v_lots := v_lots || v_bat;
  end loop;

  -- =========================================================================
  -- SCÉNARIO 1 — ERREUR DE TRANSPORT, puis NOUVELLE TENTATIVE
  -- =========================================================================
  v_try := public.mock_cnda_send(v_lots[1], 'erreur_reseau');
  assert v_try.status = 'erreur', 'Une coupure réseau se journalise comme une erreur.';
  assert v_try.retryable, 'Une coupure réseau est une erreur passagère : elle se rejoue.';
  assert v_try.transport = 'mock',
    'Un envoi simulé doit être identifiable comme tel : le dossier ne doit pas pouvoir le présenter comme réel.';
  assert (select status from public.transmission_batches where id = v_lots[1]) = 'prepare',
    'Un échec ne fait pas passer le lot à « envoyé ».';
  assert app.batch_teletransmission_status(v_lots[1]) = 'erreur_transport',
    'Le statut du lot doit refléter l''échec de transport.';

  select * into r from public.transmission_retry_advice(v_lots[1]);
  assert r.should_retry, format('Une reprise devait être conseillée : %s', r.reason);
  assert r.retry_after is not null, 'Le conseil doit dire à partir de quand réessayer.';

  -- La reprise aboutit. La tentative ratée reste au journal, à côté.
  v_try := public.mock_cnda_send(v_lots[1], 'succes');
  assert v_try.attempt_number = 2, 'La reprise porte le rang 2.';
  assert (select count(*) from public.transmissions where batch_id = v_lots[1]) = 2,
    'Le journal conserve la tentative ratée à côté de la réussie.';
  assert app.batch_teletransmission_status(v_lots[1]) = 'attente_rsp',
    'Après un envoi accepté et sans retour, le lot attend son RSP.';

  select * into r from public.transmission_retry_advice(v_lots[1]);
  assert not r.should_retry, 'Un envoi accepté n''a rien à réessayer.';

  -- =========================================================================
  -- SCÉNARIO 2 — MESSAGE DE SERVICE : rejet global du fichier
  -- =========================================================================
  v_ret := public.mock_cnda_return(v_lots[1], 'message_service');
  assert v_ret.kind = 'message_service' and v_ret.reference = '2111',
    'Le message de service doit être classé et référencé.';
  assert v_ret.batch_id = v_lots[1],
    'Le retour se rattache au lot par l''identification de fichier du type 000.';
  assert v_ret.invoice_id is not null,
    'Le lot ne portant qu''une facture, le retour doit s''y rattacher aussi.';
  assert not v_ret.parsed,
    'Rien n''est analysé tant qu''ETS-DT-003 manque : seul le brut est conservé.';
  assert app.batch_teletransmission_status(v_lots[1]) = 'message_de_service',
    'Un message de service rejette le lot en bloc.';

  -- DOUBLON : relever deux fois la même boîte ne crée pas deux lignes.
  v_ret2 := public.mock_cnda_return(v_lots[1], 'message_service');
  assert v_ret2.id = v_ret.id, 'Un retour reçu deux fois ne doit être enregistré qu''une.';
  assert (select count(*) from public.return_files where batch_id = v_lots[1]) = 1,
    'Le doublon a créé une seconde ligne.';

  -- Et la reprise devient possible : c'est la suite naturelle d'un rejet global.
  declare v_neuf public.transmission_batches;
  begin
    v_neuf := public.repackage_batch(v_lots[1], 'Message de service 2111 (simulation).');
    assert v_neuf.repackaged_from = v_lots[1],
      'Le lot de reprise doit désigner celui qu''il remplace.';
    assert v_neuf.number <> (select number from public.transmission_batches where id = v_lots[1]),
      'Le lot de reprise porte un rang neuf.';
  end;

  -- =========================================================================
  -- SCÉNARIO 3 — PAIEMENT 531
  -- =========================================================================
  perform public.mock_cnda_send(v_lots[2], 'succes');
  v_ret := public.mock_cnda_return(v_lots[2], 'paiement_531');
  assert v_ret.kind = 'rsp' and v_ret.reference = '531',
    'Le RSP de paiement doit être classé en RSP, référence 531.';
  assert app.batch_teletransmission_status(v_lots[2]) = 'paye',
    'Un RSP 531 solde le lot.';
  assert not exists (select 1 from public.batches_awaiting_return() where batch_id = v_lots[2]),
    'Un lot payé ne figure plus parmi les lots en attente.';

  -- =========================================================================
  -- SCÉNARIO 4 — REJET OU SIGNALEMENT 900
  -- =========================================================================
  perform public.mock_cnda_send(v_lots[3], 'succes');
  v_ret := public.mock_cnda_return(v_lots[3], 'rejet_900');
  assert v_ret.kind = 'rsp' and v_ret.reference = '900',
    'Le RSP 900 doit être classé en RSP, référence 900.';
  assert app.batch_teletransmission_status(v_lots[3]) = 'rejet_ou_signalement',
    'Le volet technique range rejets et signalements sous la même référence 900 : le statut ne tranche pas.';

  -- =========================================================================
  -- SCÉNARIO 5 — RETOUR INCONNU, puis MALFORMÉ
  -- =========================================================================
  perform public.mock_cnda_send(v_lots[4], 'succes');

  -- En-tête B2 lisible, aucune référence dans le nom : rattaché, non classé.
  v_ret := public.mock_cnda_return(v_lots[4], 'inconnu');
  assert v_ret.kind = 'inconnu',
    format('Sans signal exploitable, le classement doit rester inconnu, obtenu « %s ».', v_ret.kind);
  assert v_ret.batch_id = v_lots[4],
    'Le rattachement vient de l''en-tête, pas du nom : il doit tenir.';
  assert app.batch_teletransmission_status(v_lots[4]) = 'retour_a_classer',
    'Un retour non classé doit se voir dans le statut, et non passer pour un paiement.';

  -- Ni en-tête B2, ni référence : ni classement, ni rattachement. Le brut reste.
  v_ret := public.mock_cnda_return(v_lots[4], 'malforme');
  assert v_ret.kind = 'inconnu' and v_ret.batch_id is null,
    'Un retour illisible ne doit se rattacher à aucun lot.';
  assert v_ret.content like 'contenu illisible%',
    'Le contenu brut d''un retour illisible doit être conservé tel quel.';

  -- =========================================================================
  -- IDEMPOTENCE ET ANTI-DOUBLON DE L'ENVOI
  -- =========================================================================
  -- La même clé rejouée rend la même tentative : c'est ce qui rend un worker
  -- sûr après une coupure survenue APRÈS que le serveur a pris le message.
  declare v_a public.transmissions; v_b public.transmissions; v_bat5 uuid;
  begin
    v_inv := public.cnda_prepare_case('07');
    v_bat5 := gen_random_uuid();
    insert into public.transmission_batches (id, company_id, number, status)
    values (v_bat5, v_comp, 'LOT-2026-950', 'prepare');
    insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
    values (v_bat5, v_inv.id, v_comp, 'prepare');
    perform public.build_b2_file(v_bat5);

    v_a := public.mock_cnda_send(v_bat5, 'succes', 'worker-2026-08-31-001');
    v_b := public.mock_cnda_send(v_bat5, 'succes', 'worker-2026-08-31-001');
    assert v_a.id = v_b.id, 'Le même appel rejoué doit rendre la même tentative.';
    assert (select count(*) from public.transmissions where batch_id = v_bat5) = 1,
      'Une clé d''idempotence rejouée a créé une seconde tentative.';

    -- Sans clé, l'anti-doublon reste : le Frontal ne doit pas recevoir deux
    -- fois le même lot, et son rang ne peut pas resservir avant 160 jours.
    assert test.raises(format($q$select public.mock_cnda_send('%s', 'succes')$q$, v_bat5),
                       'already_transmitted'),
      'Le même fichier a pu être transmis deux fois.';
  end;
end
$$;

reset role;
rollback;

\echo '   ok'
