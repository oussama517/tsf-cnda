\echo '-- 23 : journal des transmissions et registre des cas CNDA'

begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'ad000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'ad000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'ad000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_file public.transmission_files;
  v_try  public.transmissions;
  r      record;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  -- === Le plan publié =====================================================
  --
  -- Vingt-huit lignes au classeur révision 6 : vingt-quatre cas passants dont
  -- le 15 Bis, trois cas non passants, un test technique.
  assert (select count(*) from public.cnda_test_cases()) = 28,
    format('28 cas attendus au plan de tests, %s trouvés.',
           (select count(*) from public.cnda_test_cases()));
  assert (select count(*) from public.cnda_test_cases() where selected_for_exam) = 11,
    'Onze cas sont retenus pour l''examen de conformité.';
  assert (select count(*) from public.cnda_test_cases()
           where required_evidence = 'B2 + papier') = 5,
    'Cinq cas exigent le support papier : 15, 16, 19, 22 et 23.';
  assert exists (select 1 from public.cnda_test_cases()
                  where case_code = '15 Bis' and selected_for_exam),
    'Le cas 15 Bis figure au plan et est retenu pour l''examen.';

  -- Tant qu'aucune facture n'est rattachée, chaque ligne reste à jouer.
  assert (select count(*) from public.cnda_test_plan() where status = 'a_jouer') = 28,
    'Sans rattachement, les vingt-huit lignes du plan doivent être « à jouer ».';

  -- === Un cas joué ========================================================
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-TJ-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-CAS-0003', 'transport', 'brouillon',
    'Cas 03', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  -- Le rattachement passe par la fonction, qui vérifie que le code existe au
  -- plan publié et que la facture produirait bien un flux B2.
  perform public.link_cnda_test_case('03', c_inv);

  assert test.raises($q$select public.link_cnda_test_case('15bis',
    (select id from public.invoices limit 1))$q$, 'unknown_test_case'),
    'Un code de cas absent du plan publié doit être refusé : « 15bis » n''est pas « 15 Bis ».';

  select * into r from public.cnda_test_plan() where case_code = '03';
  assert r.status = 'facture_saisie',
    format('Une facture saisie sans fichier doit être « facture_saisie », obtenu « %s ».', r.status);
  assert r.invoice_number = 'F-CAS-0003', 'Le numéro de facture doit remonter au plan.';

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-703', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  v_file := public.build_b2_file(c_bat);

  select * into r from public.cnda_test_plan() where case_code = '03';
  assert r.status = 'fichier_produit',
    format('Un fichier produit et non transmis doit être « fichier_produit », obtenu « %s ».', r.status);
  assert r.b2_file_id = '703',
    format('L''identification de fichier attendue « 703 », obtenue « %s ».', r.b2_file_id);

  -- === Le journal des tentatives ==========================================
  --
  -- Une tentative ratée n'efface pas la précédente et ne fait pas partir le
  -- lot : elle s'ajoute, et se relit.
  v_try := public.record_transmission_attempt(
    c_bat, 'manuel', 'erreur', '', 'RSV_UNREACHABLE',
    'Poste de télétransmission injoignable.');
  assert v_try.attempt_number = 1, 'La première tentative porte le rang 1.';
  assert (select status from public.transmission_batches where id = c_bat) = 'prepare',
    'Une tentative en erreur ne doit pas faire passer le lot à « envoyé ».';

  select * into r from public.cnda_test_plan() where case_code = '03';
  assert r.status = 'erreur_transport',
    format('Après un échec d''envoi, le statut attendu est « erreur_transport », obtenu « %s ».', r.status);

  v_try := public.record_transmission_attempt(c_bat, 'manuel', 'accepte', 'export-manuel');
  assert v_try.attempt_number = 2, 'La seconde tentative porte le rang 2.';
  assert v_try.content_sha256 = v_file.sha256,
    'La tentative doit porter l''empreinte du fichier réellement remis au transport.';
  assert (select status from public.transmission_batches where id = c_bat) = 'envoye',
    'Une tentative acceptée fait passer le lot à « envoyé ».';
  assert (select count(*) from public.transmissions where batch_id = c_bat) = 2,
    'Le journal conserve la tentative ratée à côté de la réussie.';

  select * into r from public.cnda_test_plan() where case_code = '03';
  assert r.status = 'attente_rsp',
    format('Après un envoi accepté et sans retour, le statut attendu est « attente_rsp », obtenu « %s ».', r.status);
  assert r.sent_at is not null, 'La date d''envoi doit remonter au plan.';

  -- === Le retour décide du sort ===========================================
  perform public.import_return_file(
    'RSP-531.txt', split_part(v_file.content, E'\n', 1) || E'\nRSP', 'rsp', '531');
  select * into r from public.cnda_test_plan() where case_code = '03';
  assert r.status = 'paye',
    format('Un RSP 531 doit donner le statut « paye », obtenu « %s ».', r.status);
  assert r.return_reference = '531', 'La référence du retour doit remonter au plan.';

  -- === Une tentative est un fait ==========================================
  assert test.raises(format($q$
    update public.transmissions set status = 'accepte' where id = '%s'
  $q$, v_try.id)),
    'Une tentative de transmission a pu être réécrite depuis l''application.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Aucun envoi ne s'enregistre comme accepté sur un fichier que le contrôle
-- avant envoi refuse. Sans cela, le journal attesterait d'une transmission que
-- le serveur Frontal rejettera.
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  c_job constant uuid := 'ae000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'ae000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'ae000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_content text;
begin
  perform test.login('c1000000-0000-0000-0000-000000000001');
  select id into v_comp from public.companies where id = 'c0000000-0000-0000-0000-000000000001';
  select id into v_pat  from public.patients where company_id = v_comp and first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where company_id = v_comp and registration = 'AD-001-EF';
  select id into v_drv  from public.drivers where company_id = v_comp limit 1;
  select id into v_fund from public.health_funds where company_id = v_comp limit 1;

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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-TJ-002', date '2025-07-01',
    (select id from public.prescribers where company_id = v_comp limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-CAS-0004', 'transport', 'brouillon',
    'Fichier abîmé', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-704', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  select content into v_content from public.transmission_files where batch_id = c_bat;
  alter table public.transmission_files disable trigger transmission_files_immutable;
  update public.transmission_files
     set content = substring(v_content from 1 for 120) || substring(v_content from 129)
   where batch_id = c_bat;

  assert test.raises(format($q$
    select public.record_transmission_attempt('%s', 'manuel', 'accepte')
  $q$, c_bat), 'preflight_failed'),
    'Un envoi a pu être enregistré comme accepté sur un fichier que le contrôle refuse.';

  -- Un échec, lui, s'enregistre toujours : c'est précisément ce qu'il faut
  -- pouvoir tracer quand le fichier est mauvais.
  perform public.record_transmission_attempt(
    c_bat, 'manuel', 'refuse', '', 'PREFLIGHT', 'Fichier refusé par le contrôle avant envoi.');
  assert (select count(*) from public.transmissions where batch_id = c_bat) = 1,
    'Une tentative refusée doit rester enregistrable.';

  alter table public.transmission_files enable trigger transmission_files_immutable;
end
$$;

rollback;

\echo '   ok'
