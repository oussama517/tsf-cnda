\echo '-- 26 : bibliothèque des cas de pré-examen et séparation des deux modes'

-- ---------------------------------------------------------------------------
-- LA QUESTION QUE CE TEST DOIT TRANCHER
--
-- Un cas prérempli et une saisie partie de zéro doivent produire EXACTEMENT le
-- même résultat. S'ils divergeaient, la bibliothèque ne ferait pas gagner du
-- temps : elle fabriquerait un second logiciel, qu'on présenterait au CNDA sans
-- l'avoir éprouvé.
--
-- Les assertions de montants ci-dessous sont donc les mêmes que celles des
-- suites 14 et 18, obtenues par l'autre chemin.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_catalogue record;
  v_draft   jsonb;
  v_invoice public.invoices;
  v_base    bigint;
  v_amc     bigint;
  v_kind    text;
begin
  -- === Le catalogue =======================================================
  -- Vingt-quatre cas passants, et les trois non passants que le test 45
  -- éprouve (20260918120000_cas_non_passants_bibliotheque).
  assert (select count(*) from public.cnda_case_catalog() where case_code not like 'NP %') = 24,
    format('24 cas passants attendus à la bibliothèque, %s trouvés.',
           (select count(*) from public.cnda_case_catalog() where case_code not like 'NP %'));
  assert (select count(*) from public.cnda_case_catalog()) = 27,
    format('27 cas attendus à la bibliothèque, passants et non passants, %s trouvés.',
           (select count(*) from public.cnda_case_catalog()));
  assert (select count(*) from public.cnda_case_catalog() where available) = 27,
    'En mode pré-examen, tous les cas doivent être injectables.';

  -- Les cas multi-trajets du cahier, comptés dans la bibliothèque.
  select * into v_catalogue from public.cnda_case_catalog() where case_code = '16';
  assert v_catalogue.trip_count = 5,
    format('Le cas 16 compte cinq trajets, %s trouvés.', v_catalogue.trip_count);
  select * into v_catalogue from public.cnda_case_catalog() where case_code = '15';
  assert v_catalogue.trip_count = 3, 'Le cas 15 compte trois trajets.';
  select * into v_catalogue from public.cnda_case_catalog() where case_code = '22';
  assert v_catalogue.trip_count = 4, 'Le cas 22 compte quatre trajets.';

  -- === Un cas injecté passe par le PARCOURS NORMAL ========================
  --
  -- `cnda_case_draft()` ne rend qu'une saisie. C'est `upsert_b2_invoice_draft()`
  -- — la même fonction que le parcours de l'application — qui la matérialise,
  -- et `apply_invoice_pricing()` qui calcule.
  v_draft := public.cnda_case_draft('03');
  assert v_draft ->> 'case_code' = '03', 'La charge utile doit nommer son cas.';

  -- Rien n'a encore été écrit : une charge utile n'est pas une facture.
  assert not exists (select 1 from public.invoices where title like 'Cas 03%'),
    'cnda_case_draft() ne doit RIEN écrire.';

  v_invoice := public.upsert_b2_invoice_draft(
    (v_draft -> 'payload') || jsonb_build_object(
      'invoice', (v_draft -> 'payload' -> 'invoice') || jsonb_build_object('title', 'Cas 03')));

  -- Forfait 13,00 € + (68 − 4) × 1,22 € = 91,08 €. C'est le montant obtenu par
  -- l'autre chemin dans la suite 14 : les deux convergent.
  select sum(base_cents) into v_base from public.invoice_lines
   where invoice_id = v_invoice.id;
  assert v_base = 10608,
    format('Cas 03 : dépense attendue 10608 centimes (FX2 Grenoble), obtenue %s.', v_base);

  -- === Le cas 23 impose FX2 par le MOTEUR, pas par la charge utile =========
  assert (v_draft -> 'payload' -> 'invoice' ->> 'forfait_kind') = 'fx1',
    'La charge utile propose FX1 : le forfait Grande Ville ne se saisit pas.';

  v_draft := public.cnda_case_draft('23');
  assert (v_draft -> 'payload' -> 'invoice' ->> 'forfait_kind') = 'fx1',
    'Le cas 23 non plus ne préremplit pas FX2.';
  assert (v_draft -> 'payload' -> 'transports' -> 0 ->> 'grande_ville_eligible')::boolean,
    'Le cas 23 doit porter l''éligibilité sur le LIEU, pas sur le forfait.';

  v_invoice := public.upsert_b2_invoice_draft(
    (v_draft -> 'payload') || jsonb_build_object(
      'invoice', (v_draft -> 'payload' -> 'invoice') || jsonb_build_object('title', 'Cas 23')));

  -- 28,00 € (13 + 15 « Grande ville ») + (44 − 4) × 1,22 € = 76,80 €.
  select base_cents into v_base from public.invoice_lines
   where invoice_id = v_invoice.id and code = 'fx';
  assert v_base = 2800,
    format('Cas 23 : le moteur devait imposer le forfait Grande Ville, obtenu %s.', v_base);

  -- === Le cas 21, C2S : la part complémentaire vient du tiers payant ========
  v_draft := public.cnda_case_draft('21');
  assert (v_draft -> 'payload' -> 'invoice' ->> 'advance_waiver') = 'totale',
    'Le tiers payant AMO et AMC se traduit par une dispense totale.';
  assert (v_draft -> 'payload' -> 'prescription' ->> 'mutual_id') is not null,
    'Un cas en tiers payant AMC doit rattacher une mutuelle.';

  v_invoice := public.upsert_b2_invoice_draft(
    (v_draft -> 'payload') || jsonb_build_object(
      'invoice', (v_draft -> 'payload' -> 'invoice') || jsonb_build_object('title', 'Cas 21')));
  select sum(amc_cents) into v_amc from public.invoice_lines where invoice_id = v_invoice.id;
  assert v_amc > 0,
    'Cas 21 : la complémentaire doit porter le ticket modérateur.';

  -- === Le cas 16 : maternité, et cinq trajets qui s'enchaînent =============
  v_draft := public.cnda_case_draft('16');
  assert (v_draft -> 'payload' -> 'beneficiary' ->> 'insurance_nature') = '30',
    'Le cas 16 relève de la maternité.';
  assert (v_draft -> 'payload' -> 'prescription' ->> 'maternity_date') = '2025-02-01',
    'La date présumée de grossesse du cas 16 doit être préremplie.';
  assert jsonb_array_length(v_draft -> 'payload' -> 'transports') = 5,
    'Le cas 16 porte cinq trajets.';

  v_invoice := public.upsert_b2_invoice_draft(
    (v_draft -> 'payload') || jsonb_build_object(
      'invoice', (v_draft -> 'payload' -> 'invoice') || jsonb_build_object('title', 'Cas 16')));

  -- Le contrôle de chaînage du cas NP 01 ne doit PAS se déclencher : les cinq
  -- trajets du cas 16 s'enchaînent, et c'est la contre-épreuve.
  assert not exists (select 1 from public.b2_invoice_readiness(v_invoice.id)
                      where code = 'transport.chain_broken'),
    'Les trajets du cas 16 s''enchaînent : le contrôle ne doit rien signaler.';

  -- === Le préremplissage s'arrête AVANT ce que le CNDA vient observer ======
  --
  -- `cnda_prepare_case()` compose les deux fonctions existantes et produit un
  -- BROUILLON. Tout ce qui suit reste à faire, exactement comme après une
  -- saisie partie de zéro.
  v_invoice := public.cnda_prepare_case('05');
  assert v_invoice.status = 'brouillon',
    format('Un cas prérempli produit un brouillon, obtenu « %s ».', v_invoice.status);
  assert v_invoice.validated_at is null,
    'Un cas prérempli ne doit jamais arriver validé.';

  -- Le contrôle de complétude réclame la suite, et c'est le propos.
  assert exists (select 1 from public.b2_invoice_readiness(v_invoice.id)
                  where code like '%signature%'),
    'Les signatures doivent rester à recueillir : la bibliothèque ne les fabrique pas.';

  -- Le supplément n° 01 de la caisse 381 vaut 7,11 €, et il est bien passé par
  -- le moteur tarifaire.
  select base_cents into v_base from public.invoice_lines
   where invoice_id = v_invoice.id and code = 'sx1';
  assert v_base = 711,
    format('Cas 05 : supplément attendu 711 centimes, obtenu %s.', v_base);

  -- === Le cas 22 : les quatre week-ends sont majorés =======================
  v_draft := public.cnda_case_draft('22');
  v_invoice := public.upsert_b2_invoice_draft(
    (v_draft -> 'payload') || jsonb_build_object(
      'invoice', (v_draft -> 'payload' -> 'invoice') || jsonb_build_object('title', 'Cas 22')));
  assert not exists (
    select 1 from unnest(app.invoice_transport_ids(v_invoice.id)) as x(id),
         lateral app.trip_pricing(x.id, 'fx1') p
     where p.surcharge = 'aucune'),
    'Les quatre trajets du cas 22 sont pris en charge un week-end : tous doivent être majorés.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- LE MODE EXAMEN FERME LA PORTE, ET RIEN D'AUTRE.
--
-- « Pour la PHASE de CONFORMITÉ, les factures doivent être saisies, et non
--   préparées à l'avance, de façon à vérifier le bon fonctionnement des
--   méthodes de facturation, au plus proche des conditions réelles des
--   utilisateurs finaux. »
--
-- Le moteur, le générateur et les contrôles restent EXACTEMENT les mêmes : le
-- mode ne doit pas créer un second logiciel.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b1000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'b1000000-0000-0000-0000-000000000002';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_base bigint;
begin
  select id into v_comp from public.companies limit 1;
  update public.companies set cnda_mode = 'examen' where id = v_comp;

  -- La bibliothèque devient inaccessible, et l'écran doit pouvoir le dire
  -- AVANT le clic plutôt que d'échouer dessus.
  assert not exists (select 1 from public.cnda_case_catalog() where available),
    'En mode examen, aucun cas ne doit être annoncé injectable.';
  assert test.raises($q$select public.cnda_case_draft('03')$q$, 'cnda_exam_mode'),
    'En mode examen, le préremplissage doit être refusé.';
  -- Et la composition ne doit pas ouvrir une porte dérobée : elle passe par la
  -- même fonction, donc par le même refus.
  assert test.raises($q$select public.cnda_prepare_case('03')$q$, 'cnda_exam_mode'),
    'En mode examen, aucune voie détournée ne doit préremplir une facture.';

  -- ... et la saisie normale continue de produire EXACTEMENT le même montant.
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
    c_job, v_comp, v_pat, 'taxi', 'termine', '38-Grenoble', '38-Bourgoin-Jallieu',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
    'aller', '38185', '38053', 68, v_drv, v_car, 1
  );
  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on,
    prescriber_id, coverage_rate, health_fund_id
  ) values (
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-EX-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-EX-0001', 'transport', 'brouillon',
    'Saisie en conditions réelles', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');

  select sum(base_cents) into v_base from public.compute_invoice_pricing(c_inv);
  assert v_base = 10608,
    format('Le mode examen doit tarifer à l''identique : 10608 attendu, %s obtenu.', v_base);
end
$$;

reset role;
rollback;

\echo '   ok'
