\echo '-- 29 : conformité de l''en-tête et du pied de fichier (ETS-DT-003)'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Trois zones du fichier portaient une valeur que les documents du GIE
-- contredisent. Aucune ne se voit à l'écran, aucune ne fait échouer la
-- production du fichier : elles ne se manifestent qu'au rejet, ou pire, par un
-- acheminement silencieux vers le mauvais organisme.
--
-- Chaque assertion ci-dessous recopie une ligne d'ETS-DT-003 v02.20 ou de
-- VALID-PTV-001 v1.05, et vérifie la POSITION ABSOLUE dans l'enregistrement —
-- pas seulement la cohérence de notre plan avec lui-même.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- La règle de composition, éprouvée pour elle-même.
--
-- ETS-DT-003 [00028] : six zéros, grand régime, centre informatique, organisme
-- destinataire. Quatorze caractères.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
begin
  -- L'exemple opposable de VALID-PTV-001 § 3.1 : à la boîte
  -- « 01996@996.01.rss.fr » correspond le numéro « 00000001000996 ».
  assert app.b2_recipient_number('01', '000', '996') = '00000001000996',
    format('Exemple VALID-PTV-001 § 3.1 non reproduit : obtenu %s.',
           app.b2_recipient_number('01', '000', '996'));

  -- La seconde boîte du frontal de Validation, même paragraphe.
  assert app.b2_recipient_number('02', '000', '997') = '00000002000997',
    format('Seconde boîte du frontal non reproduite : obtenu %s.',
           app.b2_recipient_number('02', '000', '997'));

  -- Notre propre acheminement de recette.
  assert app.b2_recipient_number('01', '000', '348') = '00000001000348',
    format('Acheminement CNDA attendu 00000001000348, obtenu %s.',
           app.b2_recipient_number('01', '000', '348'));

  assert length(app.b2_recipient_number('1', '0', '9')) = 14,
    'Le numéro fait toujours quatorze caractères, quelles que soient les longueurs saisies.';

  -- Le cadrage à droite est la règle : « 9 » est l'organisme 009, pas 900.
  assert app.b2_recipient_number('1', '0', '9') = '00000001000009',
    format('Cadrage à droite incorrect : obtenu %s.', app.b2_recipient_number('1', '0', '9'));

  -- --- Le refus vaut mieux que le remplissage ------------------------------
  --
  -- Un régime absent produirait « 00 », soit un numéro d'apparence correcte
  -- acheminé vers un organisme arbitraire. C'est précisément l'erreur que ce
  -- lot corrige : elle ne doit pas pouvoir revenir par une donnée creuse.
  assert test.raises($q$select app.b2_recipient_number('', '000', '348')$q$,
                     'b2_recipient_regime'),
    'Un grand régime vide doit être refusé, jamais complété par des zéros.';
  assert test.raises($q$select app.b2_recipient_number(null, '000', '348')$q$,
                     'b2_recipient_regime'),
    'Un grand régime absent doit être refusé.';
  assert test.raises($q$select app.b2_recipient_number('01', '', '348')$q$,
                     'b2_recipient_centre'),
    'Un centre informatique vide doit être refusé.';
  assert test.raises($q$select app.b2_recipient_number('01', '000', '')$q$,
                     'b2_recipient_organisme'),
    'Un organisme destinataire vide doit être refusé.';
  assert test.raises($q$select app.b2_recipient_number('A1', '000', '348')$q$,
                     'b2_recipient_regime'),
    'Un grand régime non numérique doit être refusé.';
  assert test.raises($q$select app.b2_recipient_number('001', '000', '348')$q$,
                     'b2_recipient_regime'),
    'Un grand régime de trois chiffres n''est pas un grand régime.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Les constantes sont sourcées, et plus seulement plausibles.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_row public.b2_field_constants;
begin
  -- ETS-DT-003 [00048] : « TR » pour un envoi direct aux AMO, « TO » via un
  -- OCT. C'est la zone qui porte, dans le fichier, le fait que nous
  -- n'employons pas d'OCT.
  for v_row in
    select * from public.b2_field_constants
    where field_key = 'application' and record_type in ('000', '999')
  loop
    assert v_row.value = 'TR',
      format('Le type %s doit porter l''application TR, obtenu « %s ».',
             v_row.record_type, v_row.value);
    assert v_row.confirmed,
      format('L''application du type %s est désormais sourcée : elle doit être confirmée.',
             v_row.record_type);
    assert v_row.source like 'ETS-DT-003%',
      format('La source de l''application du type %s doit citer ETS-DT-003, obtenu « %s ».',
             v_row.record_type, v_row.source);
  end loop;

  assert (select count(*) from public.b2_field_constants
           where field_key = 'application' and record_type in ('000', '999')) = 2,
    'Les types 000 et 999 portent tous deux le code application.';

  -- ETS-DT-003 [00066] : valeur littérale « B2 ».
  select * into v_row from public.b2_field_constants
  where record_type = '000' and field_key = 'version_norme';
  assert v_row.value = 'B2',
    format('Version de norme attendue B2, obtenue « %s ».', v_row.value);
  assert v_row.confirmed,
    'La version de norme est lue dans ETS-DT-003 [00066] : elle n''est plus « à confirmer ».';

  -- Norme B2 juin 2007, type 000 pos 62-65 + annexe 4 : « TA = transports
  -- sanitaires et taxis ». La zone était « à confirmer » ; elle ne l'est plus.
  select * into v_row from public.b2_field_constants
  where record_type = '000' and field_key = 'norme';
  assert v_row.value = 'TA',
    format('Norme du type 000 attendue TA (annexe 4), obtenue « %s ».', v_row.value);
  assert v_row.confirmed and v_row.source like 'Norme B2 juin 2007%',
    'La zone norme est désormais sourcée sur la norme B2 juin 2007, annexe 4.';

  -- Type 1 : les cinq zones d'en-tête que le CNDA a signalées, plus le numéro
  -- de version de norme. Valeurs du cahier des charges norme B2 juin 2007.
  select * into v_row from public.b2_field_constants
  where record_type = '1' and field_key = 'version_norme_utilisee';
  assert v_row.value = 'B2' and v_row.confirmed,
    format('Type 1 version de norme utilisée attendue B2, obtenue « %s ».', v_row.value);

  select * into v_row from public.b2_field_constants
  where record_type = '1' and field_key = 'code_norme';
  assert v_row.value = 'TA' and v_row.confirmed,
    format('Type 1 code norme attendu TA (annexe 4), obtenu « %s ».', v_row.value);

  select * into v_row from public.b2_field_constants
  where record_type = '1' and field_key = 'top_certification';
  assert coalesce(v_row.value, '') = '' and v_row.confirmed,
    format('Type 1 top certification attendu blanc (B2 non chiffrée), obtenu « %s ».', v_row.value);

  select * into v_row from public.b2_field_constants
  where record_type = '1' and field_key = 'numero_version_norme';
  assert v_row.value = '062007' and v_row.confirmed,
    format('Type 1 numéro de version de norme attendu 062007, obtenu « %s ».', v_row.value);

  select * into v_row from public.b2_field_constants
  where record_type = '1' and field_key = 'unite_monetaire';
  assert v_row.value = 'U' and v_row.confirmed,
    format('Type 1 unité monétaire attendue U (monnaie unique euros), obtenue « %s ».', v_row.value);
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le fichier tel qu'il partirait.
--
-- Les assertions portent sur des POSITIONS ABSOLUES. Vérifier par `app.b2_get`
-- seul prouverait que le plan est cohérent avec lui-même, ce qui n'est pas la
-- question : la question est de savoir ce que le Frontal lira.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'ae000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'ae000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'ae000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_t000 text; v_t999 text;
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T29-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T29-0001', 'transport', 'brouillon',
    'Conformité type 000', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-729', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');

  select content into v_t000 from public.b2_flow(c_bat) where record_type = '000';
  select content into v_t999 from public.b2_flow(c_bat) where record_type = '999';

  assert length(v_t000) = 128 and length(v_t999) = 128,
    'Les enregistrements de bornage font 128 caractères.';

  -- --- Le numéro de destinataire, positions 28 à 41 ------------------------
  assert substring(v_t000 from 28 for 14) = '00000001000348',
    format('Type 000, numéro de destinataire attendu 00000001000348, obtenu « %s ».',
           substring(v_t000 from 28 for 14));
  assert substring(v_t999 from 28 for 14) = '00000001000348',
    format('Type 999, numéro de destinataire attendu 00000001000348, obtenu « %s ».',
           substring(v_t999 from 28 for 14));

  -- Le découpage exigé par ETS-DT-003 [00028], segment par segment. Une
  -- assertion sur la chaîne entière dirait qu'elle est fausse ; celles-ci
  -- disent LEQUEL des quatre segments l'est.
  assert substring(v_t000 from 28 for 6) = '000000',
    'Les six premiers caractères du numéro de destinataire sont des zéros.';
  assert substring(v_t000 from 34 for 2) = '01',
    format('Grand régime attendu 01 en position 34-35, obtenu « %s ». C''est cette zone que l''ETS-DT-001 § 4.1.3 lit pour construire l''adresse AMO.',
           substring(v_t000 from 34 for 2));
  assert substring(v_t000 from 36 for 3) = '000',
    format('Centre informatique attendu 000 en position 36-38, obtenu « %s ».',
           substring(v_t000 from 36 for 3));
  assert substring(v_t000 from 39 for 3) = '348',
    format('Organisme destinataire attendu 348 en position 39-41, obtenu « %s ».',
           substring(v_t000 from 39 for 3));

  -- --- L'adresse AMO que ces zones produisent ------------------------------
  --
  -- ETS-DT-001 § 4.1.3 : XXYYY@YYY.XX.rss.fr, le grand régime lu en position
  -- 34-35 du type 000, l'organisme en position 17-19 du type 1. Vérifier
  -- l'adresse ici, avant même qu'un client SMTP existe, évite de découvrir
  -- l'écart le jour de la campagne.
  assert substring(v_t000 from 34 for 2) || substring(v_t000 from 39 for 3)
         || '@' || substring(v_t000 from 39 for 3) || '.'
         || substring(v_t000 from 34 for 2) || '.rss.fr'
         = '01348@348.01.rss.fr',
    format('Adresse AMO dérivée incorrecte : %s.',
           substring(v_t000 from 34 for 2) || substring(v_t000 from 39 for 3)
           || '@' || substring(v_t000 from 39 for 3) || '.'
           || substring(v_t000 from 34 for 2) || '.rss.fr');

  -- --- Le code application, position 48 ------------------------------------
  assert substring(v_t000 from 48 for 2) = 'TR',
    format('Type 000, application attendue TR (envoi direct sans OCT), obtenu « %s ».',
           substring(v_t000 from 48 for 2));
  assert substring(v_t999 from 48 for 2) = 'TR',
    format('Type 999, application attendue TR, obtenu « %s ».',
           substring(v_t999 from 48 for 2));

  -- --- La version de norme, position 66 ------------------------------------
  assert substring(v_t000 from 66 for 2) = 'B2',
    format('Version de norme attendue B2 en position 66, obtenu « %s ».',
           substring(v_t000 from 66 for 2));

  -- --- La norme du type 000, positions 62-65 (annexe 4, cadrée à gauche) ----
  assert substring(v_t000 from 62 for 4) = 'TA  ',
    format('Norme attendue « TA  » en position 62-65, obtenu « %s ».',
           substring(v_t000 from 62 for 4));

  -- --- L'en-tête de lot que lira le Frontal, positions absolues du type 1 ---
  --
  -- Norme B2 juin 2007, type 1 : ce sont exactement les zones que le support
  -- CNDA a signalées comme faisant écarter le flux du central.
  declare v_t1 text;
  begin
    select content into v_t1 from public.b2_flow(c_bat) where record_type = '1';
    assert substring(v_t1 from 70 for 2) = 'B2',
      format('Type 1 : version de norme utilisée attendue B2 en 70-71, obtenu « %s ».',
             substring(v_t1 from 70 for 2));
    assert substring(v_t1 from 79 for 2) = 'TA',
      format('Type 1 : code norme attendu TA en 79-80, obtenu « %s ».',
             substring(v_t1 from 79 for 2));
    assert substring(v_t1 from 81 for 1) = ' ',
      format('Type 1 : top certification attendu blanc en 81, obtenu « %s ».',
             substring(v_t1 from 81 for 1));
    assert substring(v_t1 from 82 for 6) = '062007',
      format('Type 1 : numéro de version de norme attendu 062007 en 82-87, obtenu « %s ».',
             substring(v_t1 from 82 for 6));
    assert substring(v_t1 from 88 for 1) = 'U',
      format('Type 1 : unité monétaire attendue U en 88, obtenu « %s ».',
             substring(v_t1 from 88 for 1));
  end;

  -- --- Cohérence avec le type 1 --------------------------------------------
  --
  -- L'organisme destinataire du numéro composé doit être celui que le lot
  -- annonce. S'ils divergeaient, l'adresse construite par le § 4.1.3 ne
  -- désignerait pas la caisse qui liquide.
  assert substring(v_t000 from 39 for 3)
       = (select substring(content from 17 for 3) from public.b2_flow(c_bat)
          where record_type = '1'),
    'L''organisme du numéro de destinataire doit être celui du type 1, position 17.';

  -- Le plan et les positions absolues doivent dire la même chose.
  assert app.b2_get(v_t000, '000', 'numero_destinataire') = '00000001000348',
    'Le plan B2 et la position absolue doivent concorder sur le numéro de destinataire.';
end
$$;

reset role;
rollback;

\echo '   ok'
