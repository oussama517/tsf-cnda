\echo '-- 36 : regroupement des lots par destinataire, et immunité du parcours CNDA'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- ETS-DT-003 § 3.2 fait regrouper les lots par destinataire, jusqu'à 999 par
-- fichier. Le cahier CNDA, lui, impose un cas, un lot, un fichier.
--
-- Les deux règles ne se contredisent pas : la seconde est plus précise et vaut
-- pour la recette. Ce test vérifie donc les deux faces — que le regroupement
-- fonctionne en production, et qu'il reste IMPOSSIBLE en mode test.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- La clé de regroupement, et le refus de grouper en recette.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job1 constant uuid := 'b5000000-0000-0000-0000-000000000001';
  c_inv1 constant uuid := 'b5000000-0000-0000-0000-000000000002';
  c_bat1 constant uuid := 'b5000000-0000-0000-0000-000000000003';
  c_bat2 constant uuid := 'b5000000-0000-0000-0000-000000000004';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_key  record;
  v_file public.transmission_files;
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
    c_job1, v_comp, v_pat, 'taxi', 'termine', 'Grenoble', 'Bourgoin-Jallieu',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
    'aller', '38185', '38053', 68, v_drv, v_car, 1
  );
  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on,
    prescriber_id, coverage_rate, health_fund_id
  ) values (
    gen_random_uuid(), v_comp, v_pat, c_job1, 'P-T36-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv1, v_comp, 'F-T36-0001', 'transport', 'brouillon',
    'Regroupement', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv1, c_job1, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv1, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv1) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat1, v_comp, 'LOT-2026-761', 'prepare'),
         (c_bat2, v_comp, 'LOT-2026-762', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat1, c_inv1, v_comp, 'prepare');

  -- === La clé, calculée par lot ===========================================
  select * into v_key from app.batch_grouping_key(c_bat1);
  assert v_key.groupable, format('Le lot devrait être groupable : %s', v_key.reason);
  assert v_key.recipient_number = '00000001000348',
    format('Le destinataire du lot doit être 00000001000348, obtenu « %s ».',
           v_key.recipient_number);
  assert v_key.emitter = '992521013',
    format('L''émetteur attendu 992521013, obtenu « %s ».', v_key.emitter);

  -- Un lot vide n'a pas de destinataire : il n'est pas groupable, et le dit.
  select * into v_key from app.batch_grouping_key(c_bat2);
  assert not v_key.groupable, 'Un lot sans facture ne peut pas être groupé.';
  assert v_key.reason like '%aucune facture%',
    format('Le motif doit nommer la cause, obtenu « %s ».', v_key.reason);

  -- === LA RECETTE NE GROUPE PAS ===========================================
  --
  -- C'est la garantie que ce lot ne change rien au parcours CNDA.
  assert test.raises(format($q$select public.build_b2_file_grouped(
      array['%s','%s']::uuid[])$q$, c_bat1, c_bat2),
    'no_grouping_in_test_mode'),
    'En mode test, un fichier porte un lot et un seul : le cahier CNDA l''impose.';

  -- === Le chemin d'un seul lot est inchangé ===============================
  v_file := public.build_b2_file(c_bat1);
  assert v_file.batch_id = c_bat1, 'Le fichier d''un lot reste ancré sur ce lot.';

  -- Il se déclare désormais dans la même table que les fichiers groupés : rien
  -- ne doit connaître deux chemins.
  assert (select count(*) from public.transmission_file_batches
           where file_id = v_file.id) = 1,
    'Un fichier à un lot porte exactement un lien.';
  assert (select lot_rank from public.transmission_file_batches
           where file_id = v_file.id) = 1,
    'Le lot unique est le premier de son fichier.';

  -- Rappeler la construction rend le même fichier, sans en créer un second.
  assert (public.build_b2_file(c_bat1)).id = v_file.id,
    'Reconstruire un fichier déjà produit doit rendre le même.';

  -- Et le contrôle avant envoi passe comme avant.
  assert not exists (select 1 from public.b2_file_preflight(c_bat1) where severity = 'error'),
    'Le contrôle avant envoi d''un lot seul ne doit rien signaler.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- En production, deux lots d'un même destinataire voyagent ensemble.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_bat1 constant uuid := 'b6000000-0000-0000-0000-000000000001';
  c_bat2 constant uuid := 'b6000000-0000-0000-0000-000000000002';
  c_bat3 constant uuid := 'b6000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid; v_fund69 uuid;
  v_file public.transmission_files;
  v_t000 text; v_t999 text;
  v_n    integer;
  v_lots integer;
  i      integer;
  v_job  uuid; v_inv uuid;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  -- LA PRODUCTION. Le numéro générique de test ne doit jamais y partir : on le
  -- retire en même temps que le mode, comme le ferait une vraie mise en
  -- service.
  update public.companies
     set b2_test_mode = false, b2_agreement_number = ''
   where id = v_comp;

  -- Une seconde caisse, pour éprouver le refus de mélanger les destinataires.
  insert into public.health_funds (id, company_id, name, grand_regime, caisse, centre)
  values (gen_random_uuid(), v_comp, 'CPAM DU RHONE', '01', '691', '9881')
  returning id into v_fund69;

  for i in 1..3 loop
    v_job := gen_random_uuid();
    v_inv := gen_random_uuid();
    insert into public.transport_jobs (
      id, company_id, patient_id, transport_type, status,
      origin_address, destination_address, scheduled_at,
      departure_at, arrival_at, direction, origin_insee, destination_insee,
      distance_km, driver_id, vehicle_id, passenger_count
    ) values (
      v_job, v_comp, v_pat, 'taxi', 'termine', 'Grenoble', 'Bourgoin-Jallieu',
      timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
      timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
      timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
      'aller', '38185', '38053', 68, v_drv, v_car, 1
    );
    insert into public.prescriptions (
      id, company_id, patient_id, transport_job_id, number, issued_on,
      prescriber_id, coverage_rate, health_fund_id
    ) values (
      gen_random_uuid(), v_comp, v_pat, v_job, format('P-T36-%s', 100 + i),
      date '2025-07-01', (select id from public.prescribers limit 1), 65,
      -- Le troisième lot part vers une autre caisse.
      case when i = 3 then v_fund69 else v_fund end
    );
    insert into public.invoices (
      id, company_id, number, kind, status, title, amount_cents,
      issued_on, forfait_kind, coverage_rate, advance_waiver
    ) values (
      v_inv, v_comp, format('F-T36-1%s', lpad(i::text, 3, '0')), 'transport',
      'brouillon', 'Regroupement production', 0, date '2025-07-01',
      'fx1', 65, 'partielle'
    );
    insert into public.invoice_transports
      (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
    values (v_inv, v_job, v_comp, 1, 'brouillon');
    insert into public.invoice_lines
      (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
    select v_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
    from public.compute_invoice_pricing(v_inv) c;

    insert into public.transmission_batches (id, company_id, number, status)
    values (case i when 1 then c_bat1 when 2 then c_bat2 else c_bat3 end,
            v_comp, format('LOT-2026-77%s', i), 'prepare');
    insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
    values (case i when 1 then c_bat1 when 2 then c_bat2 else c_bat3 end,
            v_inv, v_comp, 'prepare');
  end loop;

  -- === Les destinataires diffèrent bien ===================================
  assert (select recipient_number from app.batch_grouping_key(c_bat1))
       = (select recipient_number from app.batch_grouping_key(c_bat2)),
    'Les deux premiers lots vont au même organisme.';
  assert (select recipient_number from app.batch_grouping_key(c_bat1))
      <> (select recipient_number from app.batch_grouping_key(c_bat3)),
    'Le troisième lot va à une autre caisse : son destinataire doit différer.';
  assert (select recipient_number from app.batch_grouping_key(c_bat3)) = '00000001000691',
    format('Destinataire du troisième lot attendu 00000001000691, obtenu « %s ».',
           (select recipient_number from app.batch_grouping_key(c_bat3)));

  -- === Mélanger deux destinataires est refusé =============================
  assert test.raises(format($q$select public.build_b2_file_grouped(
      array['%s','%s']::uuid[])$q$, c_bat1, c_bat3),
    'grouping_key_mismatch'),
    'Un fichier regroupe des lots d''un MÊME numéro de destinataire : ETS-DT-003 § 3.2.';

  -- === Deux lots du même destinataire tiennent dans un fichier ============
  v_file := public.build_b2_file_grouped(array[c_bat1, c_bat2]);

  assert v_file.batch_id = c_bat1,
    'Le fichier est ancré sur son premier lot, dont l''identification sert au type 000.';
  assert (select count(*) from public.transmission_file_batches where file_id = v_file.id) = 2,
    'Le fichier porte ses deux lots.';

  select count(*) into v_lots from public.b2_flow_grouped(array[c_bat1, c_bat2])
   where record_type = '1';
  assert v_lots = 2, format('Le fichier doit contenir deux en-têtes de lot, %s trouvé(s).', v_lots);

  assert (select count(*) from public.b2_flow_grouped(array[c_bat1, c_bat2])
           where record_type = '000') = 1,
    'Un fichier n''a qu''un seul type 000, quel que soit le nombre de lots.';
  assert (select count(*) from public.b2_flow_grouped(array[c_bat1, c_bat2])
           where record_type = '999') = 1,
    'Un fichier n''a qu''un seul type 999.';
  assert (select count(*) from public.b2_flow_grouped(array[c_bat1, c_bat2])
           where record_type = '6') = 2,
    'Chaque lot garde son pied de lot.';

  -- === Le pied de fichier dit la vérité ===================================
  select content into v_t999 from public.b2_flow_grouped(array[c_bat1, c_bat2])
   where record_type = '999';
  select count(*)::integer into v_n from public.b2_flow_grouped(array[c_bat1, c_bat2]);

  assert btrim(app.b2_get(v_t999, '999', 'nombre_lots'))::integer = 2,
    format('Le type 999 doit annoncer deux lots, obtenu « %s ».',
           app.b2_get(v_t999, '999', 'nombre_lots'));
  assert btrim(app.b2_get(v_t999, '999', 'volume_fichier'))::integer = v_n,
    format('Le volume doit compter les %s enregistrements du fichier, obtenu « %s ».',
           v_n, app.b2_get(v_t999, '999', 'volume_fichier'));

  -- L'en-tête et le pied portent la même identification de fichier, celle du
  -- premier lot.
  select content into v_t000 from public.b2_flow_grouped(array[c_bat1, c_bat2])
   where record_type = '000';
  assert app.b2_get(v_t000, '000', 'identification_fichier')
       = app.b2_get(v_t999, '999', 'identification_fichier'),
    'Le type 000 et le type 999 doivent porter la même identification de fichier.';

  -- === Le contrôle avant envoi relit le FICHIER, pas le lot ===============
  --
  -- C'est le piège de ce lot : sans cela, il aurait comparé les onze
  -- enregistrements du fichier aux six d'un seul lot et annoncé un décalage
  -- qui n'existait pas.
  assert not exists (select 1 from public.b2_file_preflight(c_bat1) where severity = 'error'),
    format('Le contrôle du fichier groupé ne doit rien signaler : %s',
           (select string_agg(code || ' — ' || message, ' | ')
            from public.b2_file_preflight(c_bat1) where severity = 'error'));

  -- Interrogé depuis le second lot, il rend le même verdict : le fichier est le
  -- même.
  assert not exists (select 1 from public.b2_file_preflight(c_bat2) where severity = 'error'),
    'Le contrôle doit rendre le même verdict depuis n''importe lequel des lots portés.';

  -- === Un lot ne part qu'une fois =========================================
  assert test.raises(format($q$select public.build_b2_file_grouped(
      array['%s']::uuid[])$q$, c_bat2),
    'batch_already_in_file'),
    'Un lot déjà porté par un fichier ne peut pas repartir dans un second.';

  -- Et `build_b2_file()` interrogé sur un lot NON ancre rend le fichier
  -- groupé, au lieu d'en fabriquer un second pour ce lot seul.
  assert (public.build_b2_file(c_bat2)).id = v_file.id,
    'Un lot porté sans en être l''ancre doit rendre le fichier qui le porte.';

  -- === Le sujet compte les factures du FICHIER, pas du lot d'ancrage ======
  --
  -- ETS-DT-001 § 4.1.6.1 : « nnnnn » est le nombre de factures contenues dans
  -- le FICHIER, et « le nombre de factures est identique entre l'en-tête SMTP
  -- et le nombre de factures du fichier logique ». Le Frontal compare
  -- précisément ces deux nombres.
  declare
    v_env record;
    v_t2  integer;
  begin
    select * into v_env from public.b2_smtp_envelope(c_bat1);
    select count(*)::integer into v_t2
    from public.b2_flow_grouped(array[c_bat1, c_bat2]) where record_type = '2';

    assert v_env.invoice_count = v_t2,
      format('Le sujet doit annoncer les %s factures du fichier, il en annonce %s.',
             v_t2, v_env.invoice_count);
    assert split_part(v_env.subject, '/', 4) = lpad(v_t2::text, 5, '0'),
      format('Le dernier segment du sujet doit valoir %s, obtenu « %s ».',
             lpad(v_t2::text, 5, '0'), split_part(v_env.subject, '/', 4));

    -- Interrogé depuis le second lot, il annonce le même nombre : c'est le
    -- fichier qui compte, pas le lot par lequel on l'atteint.
    assert (select invoice_count from public.b2_smtp_envelope(c_bat2)) = v_t2,
      'Le sujet ne dépend pas du lot par lequel on demande l''enveloppe.';
  end;

  -- === Le journal retrouve le fichier depuis n'importe quel lot ============
  declare
    v_env2 record;
  begin
    select * into v_env2 from public.b2_smtp_envelope(c_bat2);
    -- Le lot 2 n'est pas l'ancre : avant ce correctif, le journal aurait
    -- répondu « aucun fichier produit pour ce lot ».
    assert (public.record_transmission_attempt(
              c_bat2, 'manuel', 'accepte', 'export-groupe', '', '',
              'cle-36-groupe', v_env2.subject)).status = 'accepte',
      'Journaliser un envoi depuis un lot porté sans en être l''ancre doit fonctionner.';
  end;

  -- === Le statut d'un lot porté n'est pas « préparé » =====================
  --
  -- La machine à états commençait par « aucun fichier ne désigne ce lot ». Le
  -- lot 2 n'est pas l'ancre : sans correctif, il aurait été annoncé « préparé »
  -- alors qu'il est parti, et le suivi aurait donné à croire qu'il restait des
  -- lots à envoyer.
  assert app.batch_teletransmission_status(c_bat2) <> 'prepare',
    format('Un lot porté par un fichier transmis n''est pas « préparé », obtenu « %s ».',
           app.batch_teletransmission_status(c_bat2));
  assert app.batch_teletransmission_status(c_bat2)
       = app.batch_teletransmission_status(c_bat1),
    'Deux lots d''un même fichier partagent son sort : ils sont partis ensemble.';

  -- === Ce que montre l'écran de regroupement ==============================
  assert (select already_in_file from public.groupable_batches() where batch_id = c_bat1),
    'Un lot déjà parti se signale comme tel.';
  assert (select groupable from public.groupable_batches() where batch_id = c_bat3),
    'Le lot resté seul est toujours groupable — avec un lot de son destinataire.';
end
$$;

reset role;
rollback;

\echo '   ok'
