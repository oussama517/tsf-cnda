\echo '-- 21 : sécurisation des données de facturation et plan de tests'

-- ---------------------------------------------------------------------------
-- § 2.7 du cahier : les données unitaires de référence, leur mode de gestion,
-- leur historique sur 27 mois et l'impossibilité de modifier l'historisé.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_missing text;
  r         record;
begin
  -- Le cahier énumère TROIS familles. Les rendre dans son ordre évite d'avoir
  -- à justifier, en séance, un classement qui lui serait étranger.
  assert (select count(distinct family) from public.secured_billing_data()) = 3,
    'Le § 2.7 énumère trois familles de données ; l''écran doit les distinguer.';

  -- Chaque donnée nommée par le cahier doit EXISTER dans le référentiel. Un
  -- paramètre renommé au fil des migrations produirait une ligne vide à
  -- l'écran, et une question à laquelle personne ne saurait répondre.
  select string_agg(d.parameter_key, ', ') into v_missing
  from public.secured_billing_data() d
  where not exists (select 1 from public.tariff_parameters t
                     where t.parameter_key = d.parameter_key);
  assert v_missing is null,
    format('Données du § 2.7 absentes du référentiel : %s.', v_missing);

  -- Et réciproquement, chacune est rattachée à la portée dont le cahier la fait
  -- dépendre : le tarif kilométrique au département, les suppléments et le
  -- seuil de trajet seul à l'organisme, le reste au national.
  assert exists (select 1 from public.secured_billing_data()
                  where parameter_key = 'tarif_km' and depends_on = 'departement'),
    'Le tarif kilométrique dépend du département d''ADS.';
  assert exists (select 1 from public.secured_billing_data()
                  where parameter_key = 'seuil_trajet_seul_km' and depends_on = 'organisme'),
    'Le seuil de trajet seul dépend de l''organisme local d''AM.';
  assert (select count(*) from public.secured_billing_data()
           where depends_on = 'national') = 13,
    'Les treize données nationales du § 2.7 ne sont pas toutes couvertes.';

  -- --- L'historique -------------------------------------------------------
  --
  -- La valeur applicable aujourd'hui doit ressortir comme telle, et l'Isère
  -- doit y montrer ses 1,22 € relevés dans l'annexe 2.
  select * into r from public.tariff_referential_history()
   where parameter_key = 'tarif_km' and scope_value = '38' and is_current;
  assert found, 'Le tarif kilométrique de l''Isère n''apparaît pas comme applicable.';
  assert r.value_cents = 122,
    format('Tarif kilométrique de l''Isère attendu 122, obtenu %s.', r.value_cents);
  assert r.source like 'Convention-cadre%',
    format('La source du tarif doit être opposable, obtenue « %s ».', r.source);

  -- « Impossibilité de modifier les données historisées ». La lecture doit le
  -- DIRE, et pas seulement le trigger le faire : c'est cette colonne que la
  -- copie d'écran montre.
  assert not r.is_editable,
    'Un paramètre en vigueur doit être signalé comme non modifiable.';
  assert not exists (select 1 from public.tariff_referential_history() where is_editable),
    'Aucun paramètre en vigueur ou passé ne doit être annoncé modifiable.';

  -- Depuis l'application, la barrière est le PRIVILÈGE : le § 9.1 du cahier des
  -- charges interdit que l'utilisateur puisse forcer ces données, et aucun rôle
  -- applicatif — pas même un administrateur de société — n'a de droit
  -- d'écriture sur cette table. La requête est refusée avant le trigger.
  assert test.raises(
    $q$update public.tariff_parameters set value_cents = 999 where parameter_key = 'tarif_km'$q$),
    'Un paramètre conventionnel a pu être réécrit depuis l''application.';

  -- --- La fenêtre de 27 mois ----------------------------------------------
  --
  -- Le barème prend effet au 01/07/2025. Vu depuis un jour situé plus de
  -- 27 mois après, et sans valeur postérieure, il reste visible parce qu'il est
  -- TOUJOURS EN VIGUEUR — une période ouverte ne sort pas de l'historique.
  assert exists (
    select 1 from public.tariff_referential_history(27, date '2028-06-01')
     where parameter_key = 'tarif_km' and scope_value = '38'),
    'Un paramètre toujours en vigueur ne doit pas disparaître de l''historique.';

  -- La fenêtre par défaut est bien celle qu'exige le cahier.
  assert (select count(*) from public.tariff_referential_history())
       = (select count(*) from public.tariff_referential_history(27)),
    'La fenêtre par défaut de l''historique doit être de 27 mois.';
end
$$;

-- La colonne « non modifiable » ne doit pas mentir : sans le filet des
-- privilèges, c'est le trigger d'historisation qui refuse. On repasse donc
-- propriétaire de la table pour l'éprouver.
reset role;

do $$
begin
  assert test.raises(
    $q$update public.tariff_parameters set value_cents = 999 where parameter_key = 'tarif_km'$q$,
    'parameter_historised'),
    'Le trigger n''a pas empêché la réécriture d''un paramètre en vigueur.';
  assert test.raises(
    $q$delete from public.tariff_parameters where parameter_key = 'tarif_km'$q$,
    'parameter_historised'),
    'Le trigger n''a pas empêché la suppression d''un paramètre en vigueur.';
end
$$;

rollback;

-- ---------------------------------------------------------------------------
-- Le journal par lot : facture, lot, identification de fichier, envoi, retour.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job     constant uuid := 'f0000000-0000-0000-0000-000000000011';
  c_pres    constant uuid := 'f1000000-0000-0000-0000-000000000011';
  c_invoice constant uuid := 'f2000000-0000-0000-0000-000000000011';
  c_batch   constant uuid := 'f3000000-0000-0000-0000-000000000011';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_file public.transmission_files;
  r      record;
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
    c_pres, v_comp, v_pat, c_job, 'P-PLAN-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_invoice, v_comp, 'F-PLAN-0001', 'transport', 'brouillon',
    'Plan de tests', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_invoice, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_invoice, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_invoice) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_batch, v_comp, 'LOT-2026-107', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_batch, c_invoice, v_comp, 'prepare');

  v_file := public.build_b2_file(c_batch);
  update public.transmission_batches set status = 'envoye', sent_at = now() where id = c_batch;

  -- Le journal par lot, qui a remplacé `test_plan_rows()` : trois lectures du
  -- même fait finissaient par en donner trois versions.
  select * into r from public.teletransmissions where lot_number = 'LOT-2026-107';

  assert r.ps_number = '992521013',
    format('Colonne « N° Facturation » attendue 992521013, obtenue %s.', r.ps_number);
  assert r.invoice_number = 'F-PLAN-0001',
    format('Colonne « N° Facture » incorrecte : %s.', r.invoice_number);
  assert r.sent_at is not null, 'Colonne « Date Envoi du Flux » vide.';

  -- Colonne « ID Fichier B2 — T0 (50-55) ». Elle est LUE dans le fichier
  -- produit, et non reconstituée depuis le numéro de lot : le classeur du CNDA
  -- doit recevoir un fait, pas une intention.
  assert r.b2_file_id = btrim(substring(split_part(v_file.content, E'\n', 1) from 50 for 6)),
    format('L''identification de fichier ne vient pas du fichier lui-même : %s.', r.b2_file_id);
  assert r.b2_file_id = '107',
    format('Identification de fichier attendue « 107 » pour LOT-2026-107, obtenue « %s ».',
           r.b2_file_id);

  -- Tant qu'aucun retour n'est relevé, la colonne est NULLE — et non vide.
  -- La distinction porte du sens : NULL dit « rien n'est arrivé », une chaîne
  -- vide dirait « un retour est arrivé, sans référence lisible ».
  assert r.return_reference is null,
    'Aucun retour n''a été relevé : la référence doit être nulle, pas vide.';

  perform public.import_return_file(
    'RSP-531.txt', split_part(v_file.content, E'\n', 1) || E'\nRSP', 'rsp', '531');
  select * into r from public.teletransmissions where lot_number = 'LOT-2026-107';
  assert r.return_reference = '531',
    format('La référence du retour reçu devait apparaître, obtenue « %s ».', r.return_reference);
end
$$;

reset role;
rollback;

\echo '   ok'
