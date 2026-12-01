\echo '-- 24 : classification des retours, rattachement et vue de télétransmission'

begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'af000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'af000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'af000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_file public.transmission_files;
  v_head text;
  g      record;
  r      public.return_files;
  v      record;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at,
    departure_at, arrival_at, direction, origin_insee, destination_insee,
    distance_km, driver_id, vehicle_id, passenger_count
  ) values (
    c_job, v_comp, v_pat, 'taxi', 'termine', 'Grenoble', 'Bourgoin-Jallieu',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
    'aller', '38185', '38053', 68, v_drv, v_car, 1
  );
  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on,
    prescriber_id, coverage_rate, health_fund_id
  ) values (
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-TM-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-TM-0001', 'transport', 'brouillon',
    'Télétransmission', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-811', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  v_file := public.build_b2_file(c_bat);
  v_head := split_part(v_file.content, E'\n', 1);

  -- =========================================================================
  -- LA CLASSIFICATION NE PRÉTEND QUE CE QU'ELLE SAIT
  -- =========================================================================
  --
  -- Un en-tête B2 recopié rattache le retour au lot : c'est le seul lien que le
  -- format garantisse. Le nom du fichier donne la référence — heuristique, et
  -- annoncée comme telle.
  select * into g from public.classify_return_file('RETOUR-2111.txt', v_head);
  assert g.batch_id = c_bat,
    'Un en-tête B2 recopié doit rattacher le retour au lot qu''il identifie.';
  assert g.kind = 'message_service',
    format('Un fichier nommé 2111 est un message de service, obtenu « %s ».', g.kind);
  assert g.reference = '2111', 'La référence lue dans le nom doit être conservée.';
  -- La confiance NOMME désormais la voie empruntée. Ce retour n'a pas
  -- d'In-Reply-To : il se rattache par l'identification de fichier du type 000,
  -- qui est le recours, et le dit.
  assert g.confidence = 'identification de fichier et nom de fichier',
    format('La confiance annoncée est inexacte : « %s ».', g.confidence);

  select * into g from public.classify_return_file('NOEMIE-531-20260831.txt', v_head);
  assert g.kind = 'rsp' and g.reference = '531',
    'Un fichier nommé 531 est un RSP de paiement.';

  select * into g from public.classify_return_file('NOEMIE-900.txt', v_head);
  assert g.kind = 'rsp' and g.reference = '900',
    'Un fichier nommé 900 est un RSP de rejet ou de signalement.';

  -- SANS SIGNAL, « INCONNU » EST LA SEULE RÉPONSE HONNÊTE.
  --
  -- La documentation ETS-DT-003 manque : classer au contenu serait inventer.
  select * into g from public.classify_return_file('retour.txt', v_head);
  assert g.kind = 'inconnu' and g.reference = '',
    format('Sans référence dans le nom, le classement doit rester inconnu, obtenu « %s ».', g.kind);
  assert g.batch_id = c_bat,
    'Le rattachement au lot ne dépend pas du nom : il vient de l''en-tête B2.';

  select * into g from public.classify_return_file('NOEMIE-531.txt', 'un texte quelconque');
  assert g.batch_id is null,
    'Un contenu qui n''a pas la forme d''un fichier B2 ne doit se rattacher à aucun lot.';
  assert g.rationale like '%128 caractères%',
    'Le motif doit expliquer pourquoi le rattachement a échoué.';

  -- Un en-tête B2 dont l'identification ne correspond à aucun lot émis.
  select * into g from public.classify_return_file(
    'retour.txt', app.b2_set(v_head, '000', 'identification_fichier', '999999'));
  assert g.batch_id is null,
    'Une identification inconnue ne doit se rattacher à aucun lot.';
  assert g.rationale like '%aucun lot%',
    'Le motif doit dire qu''aucun lot ne porte ce rang.';

  -- =========================================================================
  -- L'IMPORT SE SERT DU CLASSEUR SANS LUI OBÉIR AVEUGLÉMENT
  -- =========================================================================
  --
  -- Sans nature affirmée — le cas d'une relève automatique — c'est la
  -- proposition qui s'applique.
  r := public.import_return_file('RETOUR-2111.txt', v_head || E'\nMESSAGE DE SERVICE');
  assert r.kind = 'message_service' and r.reference = '2111',
    'Sans nature affirmée, l''import doit retenir la proposition du classeur.';
  assert r.batch_id = c_bat, 'L''import doit rattacher le retour au lot.';
  -- « Une facture, un lot, un fichier » : la facture se rattache aussi.
  assert r.invoice_id = c_inv,
    'Le lot ne portant qu''une facture, le retour doit s''y rattacher.';
  -- Le brut est conservé, et rien n'est analysé tant qu'ETS-DT-003 manque.
  assert not r.parsed,
    'Un retour ne doit pas être annoncé analysé tant que la documentation manque.';
  assert r.content like '%MESSAGE DE SERVICE%',
    'Le contenu brut doit être conservé tel quel.';

  -- Une nature affirmée par l'appelant prime sur la proposition.
  r := public.import_return_file('retour-sans-reference.txt',
                                 v_head || E'\nAUTRE', 'rsp', '900');
  assert r.kind = 'rsp' and r.reference = '900',
    'La nature affirmée par l''appelant doit primer sur la proposition du classeur.';

  -- =========================================================================
  -- LA VUE, ET LE STATUT DÉDUIT DES FAITS
  -- =========================================================================
  select * into v from public.teletransmissions where batch_id = c_bat;
  assert v.invoice_number = 'F-TM-0001', 'La vue doit porter le numéro de facture.';
  assert v.lot_number = 'LOT-2026-811', 'La vue doit porter le numéro de lot.';
  assert v.b2_filename = v_file.filename, 'La vue doit porter le nom du fichier B2.';
  assert v.b2_file_id = '811',
    format('L''identification de fichier attendue « 811 », obtenue « %s ».', v.b2_file_id);

  -- Le dernier retour reçu est un RSP 900 : rejet ou signalement. Le volet
  -- technique range les deux sous la même référence, et les séparer suppose
  -- ETS-DT-003 — le statut le dit plutôt que de trancher au hasard.
  perform public.record_transmission_attempt(c_bat, 'manuel', 'accepte', 'export');
  select * into v from public.teletransmissions where batch_id = c_bat;
  assert v.status = 'rejet_ou_signalement',
    format('Statut attendu « rejet_ou_signalement », obtenu « %s ».', v.status);
  assert v.smtp_message_id = 'export',
    'L''identifiant rendu par le transport doit remonter à la vue.';

  -- Le registre des cas parle le MÊME vocabulaire que la vue : deux mots
  -- différents pour un même fait finiraient par diverger.
  insert into public.cnda_test_executions (company_id, case_code, invoice_id)
  values (v_comp, '04', c_inv);
  assert (select status from public.cnda_test_plan() where case_code = '04')
       = v.status,
    'Le registre des cas et la vue de télétransmission doivent rendre le même statut.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le résultat de l'analyse s'écrit ; le contenu reçu, jamais.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  r public.return_files;
begin
  r := public.import_return_file('retour-libre.txt', 'contenu non structuré');
  assert r.kind = 'inconnu',
    'Un contenu non structuré et un nom sans référence donnent « inconnu ».';
  assert r.batch_id is null, 'Aucun rattachement ne doit être inventé.';

  -- Le jour où ETS-DT-003 arrivera, le parseur écrira ici — et seulement ici.
  update public.return_files
     set parsed = true, parse_error_code = '', parse_error_message = ''
   where id = r.id;
  assert (select parsed from public.return_files where id = r.id),
    'Le résultat de l''analyse doit pouvoir être écrit.';

  -- Un échec d'analyse se consigne sans perdre le brut : c'est tout l'intérêt
  -- de conserver le contenu reçu.
  update public.return_files
     set parsed = false, parse_error_code = 'NO_SPEC',
         parse_error_message = 'Documentation ETS-DT-003 absente du dossier.'
   where id = r.id;
  assert (select content from public.return_files where id = r.id) = 'contenu non structuré',
    'Le contenu brut doit survivre à un échec d''analyse.';

  assert test.raises(format($q$
    update public.return_files set content = 'réécrit' where id = '%s'
  $q$, r.id)),
    'Le contenu reçu a pu être réécrit.';
end
$$;

reset role;
rollback;

\echo '   ok'
