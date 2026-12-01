\echo '-- 22 : contrôle du fichier B2 avant envoi'

-- ---------------------------------------------------------------------------
-- Le manuel du CNDA décrit ce que le serveur Frontal vérifie en premier :
-- « les règles de contrôle de structure de la norme B2 (enchaînement des types,
--   numéricité des champs, existence des codes actes) ».
--
-- Son rejet revient sous forme de message de service, deux jours plus tard,
-- sans dire laquelle des causes possibles s'applique. Reproduire ces contrôles
-- localement transforme cet aller-retour en un message immédiat — à condition
-- qu'ils soient justes, ce que ce test éprouve dans les deux sens.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'ab000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'ab000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'ab000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-PF-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-PF-0001', 'transport', 'brouillon',
    'Contrôle avant envoi', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-500', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');

  -- --- Sans fichier, il n'y a rien à contrôler, et il faut le dire ---------
  assert exists (select 1 from public.b2_file_preflight(c_bat) where code = 'file.missing'),
    'Un lot sans fichier doit être signalé plutôt que déclaré conforme.';

  perform public.build_b2_file(c_bat);

  -- --- Un fichier sain ne porte AUCUNE erreur -----------------------------
  --
  -- L'assertion la plus utile du lot : un validateur qui refuse tout ne
  -- protège de rien, il empêche seulement de travailler.
  assert not exists (select 1 from public.b2_file_preflight(c_bat) where severity = 'error'),
    format('Un fichier conforme a été refusé : %s',
           (select string_agg(code || ' — ' || message, ' | ')
              from public.b2_file_preflight(c_bat) where severity = 'error'));

  -- Les positions encore déduites sont signalées, sans bloquer : le pré-examen
  -- se prépare en connaissance de cause.
  assert exists (select 1 from public.b2_file_preflight(c_bat)
                  where code = 'layout.unconfirmed' and severity = 'warning'),
    'Les positions non confirmées du plan doivent être rappelées avant l''envoi.';

  -- --- Le rang de lot doit évoluer pendant les 160 jours de rétention ------
  --
  -- « Pendant toute cette période de rétention, il convient de faire évoluer le
  --   n° de lot à chaque transmission. » Un rang réutilisé se fait rejeter par
  --   le Frontal, sans autre explication qu'un message de service.
  insert into public.transmission_batches (id, company_id, number, status, sent_at)
  values ('ab000000-0000-0000-0000-000000000009', v_comp, 'LOT-2025-500', 'envoye',
          now() - interval '30 days');

  assert exists (select 1 from public.b2_file_preflight(c_bat)
                  where code = 'batch.number_reused' and severity = 'error'),
    'Un rang de lot déjà transmis dans les 160 derniers jours doit être refusé.';

  -- Au-delà de la rétention, le même rang redevient acceptable.
  update public.transmission_batches set sent_at = now() - interval '200 days'
   where id = 'ab000000-0000-0000-0000-000000000009';
  assert not exists (select 1 from public.b2_file_preflight(c_bat)
                      where code = 'batch.number_reused'),
    'Passé les 160 jours de rétention, un rang de lot peut resservir.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Les contrôles de structure, éprouvés sur un fichier volontairement abîmé.
--
-- `transmission_files` est immuable — c'est ce qui garantit que l'empreinte
-- conservée est celle qui est partie. On désarme donc le trigger le temps de la
-- transaction, qui est annulée : c'est le seul moyen d'éprouver un validateur
-- sur autre chose qu'un fichier sain.
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  c_job constant uuid := 'ac000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'ac000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'ac000000-0000-0000-0000-000000000003';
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-PF-002', date '2025-07-01',
    (select id from public.prescribers where company_id = v_comp limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-PF-0002', 'transport', 'brouillon',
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
  values (c_bat, v_comp, 'LOT-2026-600', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  select content into v_content from public.transmission_files where batch_id = c_bat;
  alter table public.transmission_files disable trigger transmission_files_immutable;

  -- --- Un enregistrement qui n'a pas la bonne largeur ---------------------
  --
  -- Il décale toutes les zones suivantes, et le fichier est rejeté en bloc.
  update public.transmission_files
     set content = substring(v_content from 1 for 120)
                   || substring(v_content from 129)
   where batch_id = c_bat;
  assert exists (select 1 from public.b2_file_preflight(c_bat)
                  where code = 'file.record_width' and severity = 'error'),
    'Un enregistrement qui ne fait pas 128 caractères doit être refusé.';

  -- --- Un total de pied de lot qui ne correspond plus ---------------------
  --
  -- C'est le contrôle le plus impitoyable du Frontal : un écart d'un centime
  -- entre le type 6 et la somme des types 5 fait rejeter le lot entier.
  update public.transmission_files set content = v_content where batch_id = c_bat;
  update public.transmission_files
     set content = (
       select string_agg(
                case when f.record_type = '6'
                     then app.b2_set(l, '6', 'montant_facture', '999999')
                     else l end,
                E'\n' order by f.line_number)
       from public.b2_flow(c_bat) f
       join unnest(string_to_array(v_content, E'\n')) with ordinality as t(l, o)
         on o = f.line_number
     )
   where batch_id = c_bat;
  assert exists (select 1 from public.b2_file_preflight(c_bat)
                  where code = 'file.declared_amount' and severity = 'error'),
    'Un pied de lot dont le montant ne correspond pas aux factures doit être refusé.';

  -- --- Une zone de message sans le nom ni la version du logiciel ----------
  --
  -- Volet technique § 1.2.4 : c'est par elle que le CNDA identifie les flux.
  update public.transmission_files
     set content = (
       select string_agg(
                case when f.line_number = 1
                     then app.b2_set(l, '000', 'zone_message', '')
                     else l end,
                E'\n' order by f.line_number)
       from public.b2_flow(c_bat) f
       join unnest(string_to_array(v_content, E'\n')) with ordinality as t(l, o)
         on o = f.line_number
     )
   where batch_id = c_bat;
  assert exists (select 1 from public.b2_file_preflight(c_bat)
                  where code = 'file.software_identity_missing' and severity = 'error'),
    'Une zone de message vide doit être refusée : le CNDA n''identifierait pas le flux.';

  alter table public.transmission_files enable trigger transmission_files_immutable;
end
$$;

rollback;

\echo '   ok'
