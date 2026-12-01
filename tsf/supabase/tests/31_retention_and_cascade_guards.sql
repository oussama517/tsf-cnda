\echo '-- 31 : rétention jusqu''au RSP de paiement, et fin des cascades destructrices'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le fichier émis est ce que le CNDA demande à voir et ce qui permet de traiter
-- les RSP. Il était pourtant plus fragile que le journal des tentatives : une
-- suppression directe passait, et une cascade depuis le lot l'emportait sans
-- rien dire.
--
-- Les assertions ci-dessous prennent le rôle PROPRIÉTAIRE, et c'est délibéré.
-- Le rôle applicatif `authenticated` n'a jamais eu le droit de supprimer ces
-- lignes — aucune policy DELETE n'existe. Ce qui est éprouvé ici est donc la
-- barrière du dessous : celle qui tient même quand le privilège est accordé.
-- ---------------------------------------------------------------------------
begin;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b0000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'b0000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'b0000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_ret  public.return_files;
  v_head text;
  r      record;
begin
  select id into v_comp from public.companies where name = 'TAXIS CNDA';
  -- Ce bloc tourne en PROPRIÉTAIRE : la RLS ne filtre donc rien, et une
  -- recherche non qualifiée ramènerait volontiers une ligne de la société de
  -- démonstration. Chaque lecture porte sa société.
  select id into v_pat  from public.patients
   where company_id = v_comp and first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles
   where company_id = v_comp and registration = 'AD-001-EF';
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T31-001', date '2025-07-01',
    (select id from public.prescribers where company_id = v_comp limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T31-0001', 'transport', 'brouillon',
    'Rétention', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-731', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  -- === Le fichier émis ne se supprime plus ================================
  assert test.raises(format($q$delete from public.transmission_files where batch_id = '%s'$q$, c_bat),
                     'b2_file_indestructible'),
    'Le fichier transmis doit être indestructible, comme l''est déjà le journal des tentatives.';

  -- Et il reste immuable en modification, ce qui n'a pas changé.
  assert test.raises(format($q$update public.transmission_files set filename = 'x' where batch_id = '%s'$q$, c_bat),
                     'b2_file_immutable'),
    'Le fichier transmis reste immuable en modification.';

  -- === La cascade depuis le lot est fermée ================================
  --
  -- Avant ce lot, la clé étrangère était déclarée `on delete cascade` :
  -- supprimer le lot emportait le fichier sans que rien ne le signale.
  assert test.raises(format($q$delete from public.transmission_batches where id = '%s'$q$, c_bat)),
    'Supprimer un lot qui porte un fichier doit être refusé : la clé étrangère est en RESTRICT.';

  -- Le fichier est toujours là après la tentative.
  assert exists (select 1 from public.transmission_files where batch_id = c_bat),
    'Le fichier doit avoir survécu à la tentative de suppression du lot.';

  -- === La rétention se dit, lot par lot ===================================
  select * into r from public.batch_retention_status(c_bat);
  assert r.file_kept, 'Un fichier a été produit pour ce lot.';
  assert not r.payment_received,
    'Aucun RSP n''a encore été reçu pour ce lot.';
  assert not r.may_purge,
    'Sans RSP de paiement, l''obligation de conservation n''est pas éteinte.';
  assert r.rationale like '%§ 3.1.1%',
    format('Le motif doit citer la règle appliquée, obtenu « %s ».', r.rationale);
  assert r.rationale like '%ARL%',
    'Le motif doit rappeler qu''aucun ARL ne viendra solder l''attente pour les « autres PS ».';

  -- === Un retour reçu ne se supprime pas non plus =========================
  --
  -- Cette protection-là existait déjà : `return_files_immutable` couvre DELETE
  -- et UPDATE depuis l'origine. L'assertion la verrouille, elle ne l'introduit
  -- pas — l'asymétrie ne portait que sur le fichier émis.
  v_head := (select content from public.b2_flow(c_bat) where record_type = '000');
  v_ret := public.import_return_file('RSP-531-lot731.txt',
             v_head || E'\nRSP NOEMIE 531 — paiement.');
  assert v_ret.batch_id = c_bat, 'Le retour doit se rattacher à son lot.';

  assert test.raises(format($q$delete from public.return_files where id = '%s'$q$, v_ret.id),
                     'return_file_frozen'),
    'Un retour reçu est une preuve : il ne se supprime pas.';

  -- Il reste modifiable : la prise en compte et l'analyse s'y écrivent après
  -- coup. C'est la ligne qui est protégée, pas ses colonnes de suivi.
  perform public.acknowledge_return_file(v_ret.id);
  assert (select acknowledged_at is not null from public.return_files where id = v_ret.id),
    'Un retour doit rester modifiable pour porter son accusé de prise en compte.';

  -- === Avec le RSP de paiement, l'obligation s'éteint =====================
  select * into r from public.batch_retention_status(c_bat);
  assert r.payment_received,
    'Un retour de référence 531 vaut paiement pour le périmètre CNDA Taxi.';
  assert r.payment_reference = '531',
    format('Référence de paiement attendue 531, obtenue « %s ».', r.payment_reference);
  assert r.may_purge,
    'Le RSP de paiement reçu, la conservation d''ETS-DT-003 § 3.1.1 n''est plus exigée.';
  assert r.rationale like '%éteinte%',
    'Le motif doit dire que l''obligation est éteinte.';
end
$$;

rollback;

-- ---------------------------------------------------------------------------
-- L'arbitrage sur les références NOEMIE est écrit, et il est consultable.
--
-- Deux documents officiels se contredisent sur la référence de paiement des
-- « autres PS ». La valeur retenue ne doit pas se deviner à la lecture d'une
-- condition : elle est en table, avec sa source et celle qu'on a écartée.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_row public.noemie_payment_references;
begin
  select * into v_row from public.noemie_payment_references where reference = '531';
  assert v_row.active,
    'Pour le périmètre CNDA Taxi, 531 est la référence de paiement retenue.';
  assert v_row.source like '%CNDA%',
    'La source de 531 est le volet technique du cahier CNDA Taxi.';

  select * into v_row from public.noemie_payment_references where reference = '576';
  assert not v_row.active,
    'La référence 576 d''ETS-DT-003 est consignée mais écartée pour le périmètre CNDA Taxi.';
  assert v_row.source like '%ETS-DT-003%',
    'La source de 576 doit citer le document qui la donne.';

  -- La vue est ce que le reste du code interroge : elle ne doit montrer que
  -- l'arbitrage retenu.
  assert (select count(*) from public.noemie_payment_references_active) = 1,
    'Une seule référence de paiement est active.';
  assert (select reference from public.noemie_payment_references_active) = '531',
    'La référence active est 531.';

  -- Aucun offset n'a été inventé au passage : la table ne porte que des
  -- références, et le plan des zones NOEMIE reste vide faute de NOEMIE-PS.
  assert (select count(*) from public.noemie_field_layout) = 0,
    'Aucune position NOEMIE ne doit avoir été devinée : la norme NOEMIE-PS n''est pas fournie.';
end
$$;

reset role;
rollback;

\echo '   ok'
