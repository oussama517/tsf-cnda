\echo '-- 33 : identité de l''éditeur dans le fichier, et bibliothèque réservée à la recette'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Deux zones du fichier portent notre identité, et chacune obéit à une règle
-- différente selon le moment. La zone message doit satisfaire À LA FOIS le
-- volet technique CNDA et VALID-PTV-001 § 6.4 ; le numéro d'agrément change de
-- source selon que le CNDA a certifié ou non.
--
-- S'y ajoute une garde qui n'a rien d'esthétique : la bibliothèque de cas était
-- ouverte aux sociétés de production.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b2000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'b2000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'b2000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_row  public.companies;
  v_t000 text; v_t6 text;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  select * into v_row from public.companies where id = v_comp;
  assert v_row.b2_publisher_name = 'HK INVEST',
    format('La raison sociale de l''éditeur doit être au référentiel, obtenue « %s ».',
           v_row.b2_publisher_name);
  assert v_row.b2_software_name = 'TSF 1.0',
    'Le nom du logiciel garde exactement le sens qu''il avait.';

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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T33-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T33-0001', 'transport', 'brouillon',
    'Identité éditeur', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-733', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');

  select content into v_t000 from public.b2_flow(c_bat) where record_type = '000';
  select content into v_t6   from public.b2_flow(c_bat) where record_type = '6';

  -- === La zone message porte les deux identités ===========================
  --
  -- Positions 92 à 128, trente-sept caractères. Les deux exigences y tiennent
  -- ensemble, c'est tout l'intérêt de les composer plutôt que de choisir.
  assert btrim(substring(v_t000 from 92 for 37)) = 'TSF 1.0 - HK INVEST',
    format('Zone message attendue « TSF 1.0 - HK INVEST », obtenue « %s ».',
           btrim(substring(v_t000 from 92 for 37)));
  assert btrim(substring(v_t000 from 92 for 37)) like '%TSF 1.0%',
    'Le volet technique CNDA § 1.2.4 veut le nom du logiciel et son numéro de version.';
  assert btrim(substring(v_t000 from 92 for 37)) like '%HK INVEST%',
    'VALID-PTV-001 § 6.4 veut en plus le nom de l''éditeur.';
  assert length(substring(v_t000 from 92 for 37)) = 37,
    'La zone occupe ses trente-sept caractères, complétée par des blancs.';

  -- === Le numéro d'agrément suit le contexte ==============================
  --
  -- La société est en mode test : la consigne du cahier CNDA l'emporte.
  assert btrim(substring(v_t6 from 61 for 12)) = 'TESTCNDA0100',
    format('En mode test, le numéro d''agrément est celui du cahier, obtenu « %s ».',
           btrim(substring(v_t6 from 61 for 12)));

  select * into v_row from public.companies where id = v_comp;
  assert app.b2_agreement_value(v_row) = 'TESTCNDA0100',
    'Le mode test l''emporte sur toute autre source.';

  -- Hors mode test et sans certificat CNDA : la raison sociale de l'éditeur,
  -- tronquée à douze caractères et en majuscules (ETS-DT-003 [0661]).
  v_row.b2_test_mode := false;
  assert app.b2_agreement_value(v_row) = 'HK INVEST',
    format('Sans certificat CNDA, la raison sociale de l''éditeur doit servir, obtenue « %s ».',
           app.b2_agreement_value(v_row));

  -- Une raison sociale longue est tronquée à douze caractères, pas davantage.
  v_row.b2_publisher_name := 'Transports Sanitaires Fusion';
  assert app.b2_agreement_value(v_row) = 'TRANSPORTS S'
     and length(app.b2_agreement_value(v_row)) = 12,
    format('La raison sociale doit être tronquée à douze caractères et mise en majuscules, obtenue « %s ».',
           app.b2_agreement_value(v_row));

  -- Le certificat CNDA, une fois délivré, prend le pas sur la raison sociale.
  v_row.b2_cnda_certificate_number := 'CNDA20260001';
  assert app.b2_agreement_value(v_row) = 'CNDA20260001',
    'Un certificat CNDA délivré prime sur la raison sociale de l''éditeur.';

  -- Mais jamais sur le mode test : un flux de recette ne porte pas une
  -- identité de production.
  v_row.b2_test_mode := true;
  assert app.b2_agreement_value(v_row) = 'TESTCNDA0100',
    'Même certifié, un flux de recette porte le numéro du cahier CNDA.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- La bibliothèque de cas est un outil de recette, et le redevient.
--
-- `cnda_mode` a pour défaut « preexamen ». Avant ce lot, la garde ne regardait
-- que lui : une société de production, jamais passée en mode examen, pouvait
-- donc préremplir ses factures avec les scénarios du cahier.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp uuid;
begin
  select id into v_comp from public.companies limit 1;

  -- En mode test, la préparation reste possible : c'est son usage.
  assert (public.cnda_case_draft('03')) is not null,
    'En recette, un cas du cahier doit pouvoir être préparé.';

  -- Hors mode test, elle ne l'est plus, même en « preexamen ».
  update public.companies set b2_test_mode = false where id = v_comp;
  assert (select cnda_mode from public.companies where id = v_comp) = 'preexamen',
    'Le mode CNDA reste « preexamen » : c''est bien la nouvelle condition qui joue.';
  assert test.raises($q$select public.cnda_case_draft('03')$q$,
                     'cnda_library_test_mode_only'),
    'Une société de production ne doit pas pouvoir préremplir une facture avec un cas du cahier.';

  -- Et le refus du mode examen n'a pas bougé.
  update public.companies set b2_test_mode = true, cnda_mode = 'examen' where id = v_comp;
  assert test.raises($q$select public.cnda_case_draft('03')$q$, 'cnda_exam_mode'),
    'Le refus du mode examen doit rester en place.';
end
$$;

reset role;
rollback;

\echo '   ok'
