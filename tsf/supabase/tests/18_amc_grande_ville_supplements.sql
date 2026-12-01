\echo '-- 18 : part complémentaire, forfait Grande Ville, suppléments multiples'

-- ---------------------------------------------------------------------------
-- Ces trois règles se démontrent sur la société de recette CNDA, avec les
-- données réelles du cahier : véhicule AD-001-EF (ADS Grenoble, caisse 381,
-- Isère à 1,22 €), bénéficiaires du mémento, trajets datés de juillet 2025.
--
-- Un montant écrit ici est un montant que le CNDA contrôlera à l'examen.
-- ---------------------------------------------------------------------------

begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job     constant uuid := 'd0000000-0000-0000-0000-000000000001';
  c_pres    constant uuid := 'd1000000-0000-0000-0000-000000000001';
  c_invoice constant uuid := 'd2000000-0000-0000-0000-000000000001';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid; v_mut uuid;
  r      record;
  v_amo  bigint; v_amc bigint; v_ass bigint; v_base bigint;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients  where first_name = 'ONZE';
  select id into v_car  from public.vehicles  where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers   limit 1;
  select id into v_fund from public.health_funds limit 1;
  select id into v_mut  from public.mutuals   limit 1;

  -- Un trajet du cahier : Grenoble -> Bourgoin-Jallieu, 68 km, 01/07/2025.
  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at,
    departure_at, arrival_at, direction, origin_insee, destination_insee,
    distance_km, driver_id, vehicle_id, passenger_count
  ) values (
    c_job, v_comp, v_pat, 'taxi', 'termine',
    '3 Rue de la Liberté, 38000 Grenoble', 'Rue de la Gare, 38300 Bourgoin-Jallieu',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
    'aller', '38185', '38053', 68, v_drv, v_car, 1
  );

  -- Prise en charge à 65 %, mutuelle rattachée : c'est la C2S du cahier.
  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on,
    prescriber_id, coverage_rate, health_fund_id, mutual_id
  ) values (
    c_pres, v_comp, v_pat, c_job, 'P-CNDA-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund, v_mut
  );

  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_invoice, v_comp, 'F-CNDA-0001', 'transport', 'brouillon',
    'Recette CNDA', 0, date '2025-07-01', 'fx1', 65, 'totale'
  );

  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_invoice, c_job, v_comp, 1, 'brouillon');

  -- =========================================================================
  -- 1. LA PART COMPLÉMENTAIRE
  -- =========================================================================
  --
  -- Dispense TOTALE avec mutuelle : l'AMC porte le ticket modérateur, la part
  -- assuré est nulle. C'est la configuration des cas 15, 15 Bis, 21 et 22.
  select sum(base_cents), sum(organisme_cents), sum(amc_cents), sum(insured_cents)
    into v_base, v_amo, v_amc, v_ass
  from public.compute_invoice_pricing(c_invoice);

  -- Forfait Grande Ville 28,00 € (Grenoble) + (68 - 4) x 1,22 € = 28,00 + 78,08 = 106,08 €.
  assert v_base = 10608, format('Dépense attendue 10608 centimes, obtenue %s.', v_base);
  assert v_amo = round(10608 * 0.65),
    format('Part AMO attendue %s, obtenue %s.', round(10608 * 0.65), v_amo);
  assert v_ass = 0,
    format('En dispense totale avec mutuelle, la part assuré doit être nulle, obtenue %s.', v_ass);
  assert v_amc = v_base - v_amo,
    format('La complémentaire doit porter tout le reste : %s attendu, %s obtenu.',
           v_base - v_amo, v_amc);

  -- Dispense PARTIELLE : « TP AMO SEUL ». La complémentaire ne règle rien,
  -- c'est l'assuré qui porte le ticket modérateur. Cas 01 à 14 du cahier.
  update public.invoices set advance_waiver = 'partielle' where id = c_invoice;
  select sum(amc_cents), sum(insured_cents) into v_amc, v_ass
  from public.compute_invoice_pricing(c_invoice);
  assert v_amc = 0,
    format('En tiers payant AMO seul, la part complémentaire doit être nulle, obtenue %s.', v_amc);
  assert v_ass = v_base - v_amo,
    format('En tiers payant AMO seul, l''assuré porte le ticket modérateur : %s attendu, %s obtenu.',
           v_base - v_amo, v_ass);

  -- Dispense totale SANS mutuelle : personne ne peut régler à la place de
  -- l'assuré. Une dispense mal saisie ne doit pas faire disparaître une dette.
  update public.invoices set advance_waiver = 'totale' where id = c_invoice;
  update public.prescriptions set mutual_id = null where id = c_pres;
  select sum(amc_cents), sum(insured_cents) into v_amc, v_ass
  from public.compute_invoice_pricing(c_invoice);
  assert v_amc = 0,
    'Une dispense totale sans mutuelle ne doit pas inventer un payeur complémentaire.';
  assert v_ass = v_base - v_amo,
    'Sans mutuelle, le ticket modérateur reste à l''assuré.';
  update public.prescriptions set mutual_id = v_mut where id = c_pres;

  -- =========================================================================
  -- 2. LE FORFAIT GRANDE VILLE
  -- =========================================================================
  --
  -- La facture porte « fx1 ». Dès qu'un trajet ouvre droit au forfait Grande
  -- Ville, c'est FX2 qui s'applique : le § 9.2 du cahier des charges range les
  -- montants parmi les données non forçables, une case cochée ne peut donc pas
  -- décider du tarif. C'est le cas 23.
  update public.transport_jobs set grande_ville_eligible = true where id = c_job;

  select sum(base_cents) into v_base from public.compute_invoice_pricing(c_invoice);
  -- Forfait 28,00 € (13 + 15 « Grande ville ») + 78,08 € = 106,08 €.
  assert v_base = 10608,
    format('Avec le forfait Grande Ville, dépense attendue 10608 centimes, obtenue %s.', v_base);

  select base_cents into v_base from public.compute_invoice_pricing(c_invoice) where code = 'fx';
  assert v_base = 2800,
    format('Forfait Grande Ville attendu 2800 centimes, obtenu %s.', v_base);

  update public.transport_jobs set grande_ville_eligible = false where id = c_job;

  -- =========================================================================
  -- 3. LES SUPPLÉMENTS FORFAITAIRES MULTIPLES
  -- =========================================================================
  --
  -- Les cas 11, 13, 14 et 16 alignent « 01 - 03 ». La caisse 381 tarife le
  -- supplément n° 01 à 7,11 € et le n° 03 à 11,11 € : 18,22 € au total.
  -- L'ancien moteur ne lisait qu'un code et perdait 11,11 €.
  update public.transport_jobs
     set local_supplement_codes = array['01', '03'] where id = c_job;

  select supplement_cents into v_base from app.trip_pricing(c_job, 'fx1');
  assert v_base = 1822,
    format('Suppléments 01 + 03 attendus 1822 centimes, obtenus %s.', v_base);

  -- Le trigger de réconciliation garde le scalaire accordé avec le tableau :
  -- les six fonctions et deux structures Swift qui le lisent encore continuent
  -- de fonctionner, sans connaître le tableau.
  assert (select local_supplement_code from public.transport_jobs where id = c_job) = '01',
    'Le scalaire doit nommer le plus petit des suppléments du tableau.';

  -- Et réciproquement : écrire le scalaire seul remplace le tableau.
  update public.transport_jobs set local_supplement_code = '02' where id = c_job;
  assert (select local_supplement_codes from public.transport_jobs where id = c_job)
         = array['02'],
    'Écrire le scalaire seul doit remplacer le tableau, sans perte silencieuse.';

  update public.transport_jobs
     set local_supplement_codes = array['01', '03'] where id = c_job;

  -- =========================================================================
  -- 3 bis. LA MAJORATION NE TOUCHE PAS LE SUPPLÉMENT
  -- =========================================================================
  --
  -- « Une majoration de 50 % est appliquée sur l'ensemble des composantes du
  --   TARIF SOCLE (forfait prise en charge et accompagnement, forfait Grande
  --   Ville et tarif kilométrique) ». L'énumération est limitative : le
  --   supplément forfaitaire départemental n'en fait pas partie, pas plus que
  --   le péage ou le TPMR.
  --
  -- Huit cas du cahier ont un supplément ET une majoration — 08, 09, 13, 14,
  -- 15, 16, 18, 19. Les majorer surfacturait chacun de la moitié du supplément.
  update public.transport_jobs
     set local_supplement_codes = array['01'],
         departure_at = timestamp '2025-07-01 20:00' at time zone 'Europe/Paris',
         arrival_at   = timestamp '2025-07-01 21:21' at time zone 'Europe/Paris',
         passenger_count = 1
   where id = c_job;

  select * into r from app.trip_pricing(c_job, 'fx1');
  assert r.surcharge = 'nuit', 'Le trajet de 20 h doit être majoré.';
  -- Le supplément n° 01 de la caisse 381 vaut 7,11 €, et reste à 7,11 €.
  assert r.supplement_cents = 711,
    format('Supplément majoré à tort : 711 attendu, %s obtenu.', r.supplement_cents);
  -- Pendant que le forfait, lui, est bien majoré : 13,00 × 1,5 = 19,50 €.
  assert r.forfait_cents = 1950,
    format('Le forfait doit être majoré : 1950 attendu, %s obtenu.', r.forfait_cents);

  -- L'ABATTEMENT, lui, porte bien sur le supplément : la convention l'applique
  -- « sur la totalité des composantes de la tarification […] mais hors frais de
  -- péage et supplément TPMR ». Le supplément local n'est pas exclu.
  update public.transport_jobs set passenger_count = 3 where id = c_job;
  select * into r from app.trip_pricing(c_job, 'fx1');
  assert r.abatement_pct = 0.35, 'Trois malades : abattement de 35 %%.';
  assert r.supplement_cents = 462,
    format('Supplément abattu attendu 462 centimes (711 × 0,65), obtenu %s.',
           r.supplement_cents);

  -- Péage et TPMR échappent aux deux, et c'était déjà le cas.
  update public.transport_jobs
     set toll_cents = 800, is_tpmr = true where id = c_job;
  select * into r from app.trip_pricing(c_job, 'fx1');
  assert r.toll_cents = 800 and r.tpmr_cents = 3000,
    'Le péage et le TPMR ne se majorent ni ne s''abattent.';

  update public.transport_jobs
     set toll_cents = 0, is_tpmr = false, passenger_count = 1,
         local_supplement_codes = array['01', '03'],
         departure_at = timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
         arrival_at   = timestamp '2025-07-01 11:07' at time zone 'Europe/Paris'
   where id = c_job;

  -- =========================================================================
  -- 4. LE FLUX B2
  -- =========================================================================
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_invoice, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_invoice) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values ('d3000000-0000-0000-0000-000000000001', v_comp, 'LOT-2026-901', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values ('d3000000-0000-0000-0000-000000000001', c_invoice, v_comp, 'prepare');

  -- Type 2, positions 113-114 : la spécialité du prescripteur, « 01 » au
  -- mémento. Le plan portait la zone depuis l'origine sans que rien ne
  -- l'alimente ; deux caractères numériques obligatoires partaient à zéro.
  select content into r from public.b2_flow('d3000000-0000-0000-0000-000000000001')
   where record_type = '2';
  assert substring(r.content from 113 for 2) = '01',
    format('Spécialité du prescripteur attendue « 01 », obtenue « %s ».',
           substring(r.content from 113 for 2));

  -- Type 5 : le total complémentaire cesse d'être écrit à zéro.
  select content into r from public.b2_flow('d3000000-0000-0000-0000-000000000001')
   where record_type = '5';
  assert substring(r.content from 82 for 8)::bigint > 0,
    'Le total AMC du type 5 est resté à zéro alors que la mutuelle règle le ticket modérateur.';
  assert substring(r.content from 82 for 8)::bigint
       = (select sum(amc_cents) from public.invoice_lines where invoice_id = c_invoice),
    'Le total AMC du type 5 ne correspond pas aux lignes de la facture.';

  -- Nouvelle convention : le 4T ne porte plus les suppléments (Annexe 29 du
  -- 21/07/2021, règle 4T_001 : zones 93-101 à zéro). Ils sont facturés par
  -- l'acte SX1 en type 4, pour le total de TOUS les suppléments de la facture.
  select content into r from public.b2_flow('d3000000-0000-0000-0000-000000000001')
   where record_type = '4T';
  assert substring(r.content from 93 for 9) = '000000000',
    format('Le 4T ne doit plus porter de supplément, lu « %s ».', substring(r.content from 93 for 9));
  select content into r from public.b2_flow('d3000000-0000-0000-0000-000000000001')
   where record_type = '4' and btrim(substring(content from 74 for 5)) = 'SX1';
  assert r.content is not null, 'Les suppléments doivent être facturés par un acte SX1.';
  assert substring(r.content from 89 for 7)::bigint
       = (select sum(base_cents) from public.invoice_lines
          where invoice_id = c_invoice and code = 'sx1'),
    format('Le prix de l''acte SX1 (%s) doit totaliser les suppléments de la facture.',
           substring(r.content from 89 for 7));
end
$$;

reset role;
rollback;

\echo '   ok'
