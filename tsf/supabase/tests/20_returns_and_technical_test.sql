\echo '-- 20 : fichier du test technique et journal des retours'

-- ---------------------------------------------------------------------------
-- Le test technique du cahier tient en une consigne : produire un fichier dont
-- le seul numéro d'émetteur est faussé, le transmettre, puis MONTRER que le
-- message de service revenu a été récupéré et intégré. Les assertions suivent
-- ce fil, du fichier altéré à sa prise en compte.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job     constant uuid := 'f0000000-0000-0000-0000-000000000001';
  c_pres    constant uuid := 'f1000000-0000-0000-0000-000000000001';
  c_invoice constant uuid := 'f2000000-0000-0000-0000-000000000001';
  c_batch   constant uuid := 'f3000000-0000-0000-0000-000000000001';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_file public.transmission_files;
  v_tech record;
  v_ret  public.return_files;
  v_ret2 public.return_files;
  v_head text;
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
    c_pres, v_comp, v_pat, c_job, 'P-TECH-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );

  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_invoice, v_comp, 'F-TECH-0001', 'transport', 'brouillon',
    'Test technique', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );

  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_invoice, c_job, v_comp, 1, 'brouillon');

  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_invoice, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_invoice) c;

  -- « La mettre en lot et en fichier. »
  insert into public.transmission_batches (id, company_id, number, status)
  values (c_batch, v_comp, 'LOT-2026-042', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_batch, c_invoice, v_comp, 'prepare');

  v_file := public.build_b2_file(c_batch);

  -- =========================================================================
  -- 1. LE FICHIER DU TEST TECHNIQUE
  -- =========================================================================
  select * into v_tech from public.b2_technical_test_file(c_batch);

  v_head := split_part(v_tech.content, E'\n', 1);
  assert substring(v_head from 6 for 14) = repeat('X', 14),
    format('Le numéro d''émetteur devait être remplacé par quatorze X, obtenu « %s ».',
           substring(v_head from 6 for 14));

  -- La zone fait exactement quatorze caractères : rien ne doit déborder sur la
  -- suivante, ni la largeur de l'enregistrement changer.
  assert length(v_head) = 128,
    format('L''enregistrement altéré doit garder ses 128 caractères, obtenu %s.', length(v_head));
  assert substring(v_head from 20 for 8)
       = substring(split_part(v_file.content, E'\n', 1) from 20 for 8),
    'L''altération a débordé sur la zone suivante.';

  -- Tout le reste du fichier part tel qu'il a été produit.
  assert substring(v_tech.content from length(v_head) + 2)
       = substring(v_file.content from length(split_part(v_file.content, E'\n', 1)) + 2),
    'Seul l''en-tête devait être altéré.';

  -- Le numéro authentique est rendu, pour que la copie d'écran montre ce qui a
  -- été remplacé : les 14 chiffres des positions 6-19 (ETS-DT-001, 2111).
  assert v_tech.altered_from = '00000992521013',
    format('Le numéro d''émetteur d''origine attendu 00000992521013, obtenu « %s ».', v_tech.altered_from);

  -- Et surtout : le fichier CONSERVÉ pour le lot n'a pas bougé. C'est lui qui
  -- porte l'empreinte de ce qui est réellement parti.
  assert (select content from public.transmission_files where batch_id = c_batch)
       = v_file.content,
    'Le fichier authentique du lot a été altéré : son empreinte ne vaudrait plus rien.';

  -- =========================================================================
  -- 2. LE JOURNAL DES RETOURS
  -- =========================================================================
  --
  -- « Récupérer dans la BAL de l'émetteur le message de service de type 2111. »
  -- Le rattachement au lot passe par l'identification de fichier du type 000,
  -- positions 50-55 — la même zone que le plan de tests fait recopier.
  update public.transmission_batches set status = 'envoye', sent_at = now()
   where id = c_batch;

  v_ret := public.import_return_file(
    'RETOUR-2111.txt',
    -- Un vrai retour recopie l'en-tête du fichier auquel il répond : c'est
    -- par cette zone que l'émetteur le rattache à son lot.
    split_part(v_file.content, E'\n', 1)
      || E'\nMESSAGE DE SERVICE 2111 — NUMERO EMETTEUR INCONNU',
    'message_service', '2111');

  assert v_ret.reference = '2111', 'La référence du message de service n''est pas conservée.';
  assert v_ret.batch_id = c_batch,
    'Le retour n''a pas été rattaché au lot par l''identification de fichier du type 000.';
  assert v_ret.acknowledged_at is null,
    'Un retour tout juste relevé ne peut pas être déjà pris en compte.';

  -- Relever deux fois la même boîte aux lettres ne crée pas deux lignes.
  v_ret2 := public.import_return_file('RETOUR-2111-bis.txt', v_ret.content,
                                      'message_service', '2111');
  assert v_ret2.id = v_ret.id, 'L''import d''un retour doit être idempotent par empreinte.';
  assert (select count(*) from public.return_files) = 1,
    'Le même fichier retour a été enregistré deux fois.';

  -- =========================================================================
  -- 3. L'INTÉGRATION DANS LE LOGICIEL
  -- =========================================================================
  --
  -- C'est le mot du cahier de test : la copie d'écran doit montrer la
  -- récupération ET l'intégration. La prise en compte l'horodate.
  v_ret := public.acknowledge_return_file(v_ret.id);
  assert v_ret.acknowledged_at is not null,
    'La prise en compte du message de service n''a pas été horodatée.';

  -- Un fichier retour constate ce que la plateforme a renvoyé : il ne se
  -- réécrit pas, et ne s'efface pas.
  --
  -- Depuis l'application, la barrière est le PRIVILÈGE : `authenticated` n'a le
  -- droit d'écrire que la colonne de prise en compte, et n'a aucun droit de
  -- suppression. La requête est donc refusée avant même d'atteindre le trigger.
  assert test.raises(format($q$
    update public.return_files set content = 'autre chose' where id = '%s'
  $q$, v_ret.id)),
    'Le contenu d''un fichier retour a pu être réécrit depuis l''application.';
  assert test.raises(format($q$
    delete from public.return_files where id = '%s'
  $q$, v_ret.id)),
    'Un fichier retour a pu être supprimé depuis l''application.';

  -- =========================================================================
  -- 4. LE CONTRÔLE AVANT DÉPÔT
  -- =========================================================================
  --
  -- « S'assurer que les flux B2 ont reçu un RSP de paiement avant le dépôt de
  --   la demande de conformité. » Un message de service n'est pas un RSP : le
  --   lot reste en attente, et c'est justement ce que le test technique
  --   provoque volontairement.
  assert exists (select 1 from public.batches_awaiting_return() where batch_id = c_batch),
    'Un lot transmis sans RSP doit apparaître en attente.';
  assert (select has_service_message from public.batches_awaiting_return()
           where batch_id = c_batch),
    'Le lot en attente doit signaler qu''un message de service explique son sort.';

  -- Le RSP de paiement arrivé, le lot sort de la liste.
  perform public.import_return_file(
    'RSP-531.txt',
    split_part(v_file.content, E'\n', 1) || E'\nRSP NOEMIE 531 — PAIEMENT',
    'rsp', '531');
  assert not exists (select 1 from public.batches_awaiting_return() where batch_id = c_batch),
    'Un lot ayant reçu son RSP ne doit plus figurer parmi les lots en attente.';
end
$$;

-- La même garantie doit tenir SANS le filet des privilèges : c'est le trigger,
-- et non le seul GRANT, qui rend le fichier retour immuable. On repasse donc
-- propriétaire de la table pour l'éprouver.
reset role;

do $$
declare
  v_id uuid;
begin
  select id into v_id from public.return_files limit 1;

  assert test.raises(format($q$
    update public.return_files set content = 'autre chose' where id = '%s'
  $q$, v_id), 'return_file_frozen'),
    'Le trigger n''a pas empêché la réécriture d''un fichier retour.';
  assert test.raises(format($q$
    delete from public.return_files where id = '%s'
  $q$, v_id), 'return_file_frozen'),
    'Le trigger n''a pas empêché la suppression d''un fichier retour.';

  -- Seule la prise en compte reste modifiable, y compris propriétaire.
  update public.return_files set acknowledged_at = now() where id = v_id;
end
$$;

rollback;

-- ---------------------------------------------------------------------------
-- Hors mode test, le fichier volontairement faux n'est pas produit.
--
-- Un émetteur falsifié envoyé en production serait rejeté par le frontal et
-- polluerait la boîte aux lettres d'un établissement réel.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_batch constant uuid := 'f3000000-0000-0000-0000-000000000002';
  v_comp  uuid;
begin
  select id into v_comp from public.companies limit 1;
  insert into public.transmission_batches (id, company_id, number, status)
  values (c_batch, v_comp, 'LOT-2026-043', 'prepare');

  update public.companies
     set b2_test_mode = false, b2_agreement_number = 'CNDA20260001'
   where id = v_comp;

  assert test.raises(format($q$
    select * from public.b2_technical_test_file('%s')
  $q$, c_batch), 'technical_test_outside_test_mode'),
    'Le fichier du test technique a pu être produit hors mode test.';
end
$$;

reset role;
rollback;

\echo '   ok'
