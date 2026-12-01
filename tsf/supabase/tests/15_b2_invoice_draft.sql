\echo '-- 15 : brouillon de facture 606b depuis la saisie'

-- ---------------------------------------------------------------------------
-- Un parcours complet matérialise une facture chiffrée par le barème serveur.
--
-- C'est le chaînon qui manquait : la saisie restait en mémoire de l'appareil et
-- l'aperçu n'avait aucun instantané à remplir.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_patient constant uuid := '30000000-0000-0000-0000-000000000002';
  v_inv     public.invoices;
  v_again   public.invoices;
  v_day     date := (now() at time zone 'Europe/Paris')::date;
  v_start   timestamptz;
  v_payload jsonb;
  v_lines   integer;
  v_blocking integer;
  v_codes   text[];
begin
  -- Un jour ordinaire : la convention taxi majore le samedi dès 12 heures, le
  -- dimanche et les jours fériés, et le total de référence cesserait sinon
  -- d'être vrai.
  while extract(dow from v_day) in (0, 6) or app.is_french_holiday(v_day, '75') loop
    v_day := v_day - 1;
  end loop;
  v_start := (v_day + time '09:00') at time zone 'Europe/Paris';

  v_payload := jsonb_build_object(
    'beneficiary', jsonb_build_object(
      'id', c_patient,
      'address', '18 rue des Lilas', 'postal_code', '92100',
      'am_grand_regime', '01', 'am_caisse', '348', 'am_centre', '9881'),
    'prescriber', jsonb_build_object(
      'first_name', 'Alex', 'last_name', 'Nguyen',
      'am_number', '991122334', 'rpps', '10101010101',
      'structure_name', 'Centre fictif',
      'structure_identifier', '990000111', 'structure_identifier_kind', 'finess'),
    'prescription', jsonb_build_object(
      'number', 'P-DRAFT-001', 'issued_on', to_char(v_day, 'YYYY-MM-DD'),
      'coverage_rate', 65, 'fund', 'CPAM fictive', 'exemption_code', '4'),
    'driver', jsonb_build_object(
      'first_name', 'Claire', 'last_name', 'Martin', 'licence_number', 'PC-99-1'),
    'vehicle', jsonb_build_object(
      'registration', 'ZZ-999-ZZ', 'ads_number', '9900412',
      'ads_insee', '75056', 'ads_department', '75', 'ads_local_organisme', '751'),
    'transports', jsonb_build_array(
      jsonb_build_object(
        'origin_address', '3 rue des Peupliers',
        'destination_address', 'Centre hospitalier',
        'departure_at', to_char(v_start, 'YYYY-MM-DD"T"HH24:MI:SSOF'),
        'arrival_at', to_char(v_start + interval '35 minutes', 'YYYY-MM-DD"T"HH24:MI:SSOF'),
        'direction', 'aller', 'origin_insee', '75056', 'destination_insee', '75056',
        'destination_finess', '750000123', 'passenger_count', 1, 'distance_km', 12.4,
        'km_rate_cents', 120, 'local_supplement_code', '01', 'toll_cents', 800,
        'attestation', jsonb_build_object(
          'place', 'Paris', 'attested_on', to_char(v_day, 'YYYY-MM-DD'),
          'signature_impossible', true))),
    'invoice', jsonb_build_object(
      'forfait_kind', 'fx1', 'coverage_rate', 65,
      'advance_waiver', 'totale', 'direct_payment', true,
      'attestation_city', 'Paris', 'attestation_on', to_char(v_day, 'YYYY-MM-DD'))
  );

  v_inv := public.upsert_b2_invoice_draft(v_payload);

  -- La numérotation vient du serveur : un numéro choisi par l'appareil
  -- pourrait entrer en collision avec celui d'un autre poste.
  assert v_inv.number ~ '^F-[0-9]{4}-[0-9]+$',
    format('Numéro de facture inattendu : %s', v_inv.number);
  assert v_inv.status = 'brouillon',
    format('Une facture matérialisée doit rester un brouillon, obtenu %s.', v_inv.status);
  assert v_inv.trip_count = 1,
    format('Un trajet attendu, obtenu %s.', v_inv.trip_count);

  -- Les montants sont DÉRIVÉS du barème, jamais transmis par l'appareil : le
  -- payload n'en contient aucun.
  select count(*) into v_lines from public.invoice_lines l where l.invoice_id = v_inv.id;
  assert v_lines = 4,
    format('Quatre compartiments non nuls attendus, obtenu %s.', v_lines);
  -- Forfait Grande Ville (FX2, 28,00 €) : le trajet de ce test part d'une commune éligible.
  assert v_inv.amount_cents = 4944,
    format('Total attendu 4944 centimes, obtenu %s.', v_inv.amount_cents);
  assert not exists (
    select 1 from public.invoice_lines l
    where l.invoice_id = v_inv.id and l.base_cents <> l.organisme_cents + l.insured_cents
  ), 'Une ligne ne recoupe pas dépense = organisme + assuré.';

  -- L'attestation est portée par le TRAJET, recueillie à sa fin.
  assert exists (
    select 1 from public.transport_attestations a
    join public.invoice_transports it on it.transport_job_id = a.transport_job_id
    where it.invoice_id = v_inv.id and a.signature_impossible
  ), 'L''attestation du trajet n''a pas été enregistrée.';

  -- Ce qui reste manquant, ce sont exactement les deux signatures : le reste
  -- de la facture est complet dès la saisie.
  select array_agg(code order by code) into v_codes
  from public.b2_invoice_readiness(v_inv.id) where severity = 'error';
  assert v_codes = array['invoice.carrier_signature_missing', 'invoice.insured_signature_missing'],
    format('Manques inattendus : %s', v_codes);

  -- Rejouer le même parcours ne crée pas une seconde facture.
  v_again := public.upsert_b2_invoice_draft(v_payload || jsonb_build_object('invoice_id', v_inv.id));
  assert v_again.id = v_inv.id, 'Rejouer le brouillon a créé une seconde facture.';
  assert (select count(*) from public.invoice_transports it where it.invoice_id = v_inv.id) = 1,
    'Le trajet a été rattaché deux fois.';

  -- Le prescripteur est reconnu à son RPPS plutôt que recréé.
  select count(*) into v_lines from public.prescribers b where b.rpps = '10101010101';
  assert v_lines = 1, format('Le prescripteur a été dupliqué : %s exemplaires.', v_lines);
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Une facture validée ne se réécrit pas.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
begin
  perform public.validate_invoice(c_ready);

  assert test.raises(
    format($q$select public.upsert_b2_invoice_draft(
      jsonb_build_object('invoice_id', '%s',
                         'beneficiary', jsonb_build_object('id', '30000000-0000-0000-0000-000000000002')))$q$,
      c_ready),
    'invoice_frozen'
  ), 'Une facture validée a pu être réécrite par le brouillon.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le bénéficiaire d'une autre société reste invisible.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
-- Compte administrateur de la SECONDE société. `…-0002` appartient encore à
-- la première, avec le rôle chauffeur : s'en servir n'aurait éprouvé que la
-- séparation des rôles, pas celle des sociétés.
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;

do $$
begin
  -- La société B ne voit pas le patient de la société A : la RLS le rend
  -- introuvable, elle n'autorise pas une écriture silencieuse.
  assert test.raises(
    $q$select public.upsert_b2_invoice_draft(
      jsonb_build_object('beneficiary',
        jsonb_build_object('id', '30000000-0000-0000-0000-000000000002')))$q$,
    'beneficiary_not_found'
  ), 'Une société a pu écrire sur le bénéficiaire d''une autre.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Sans session, rien ne s'écrit.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $$
begin
  assert test.raises(
    $q$select public.upsert_b2_invoice_draft(jsonb_build_object('beneficiary', jsonb_build_object('id', gen_random_uuid())))$q$,
    'not_authenticated'
  ), 'Un brouillon a pu être écrit sans session.';
end
$$;
reset role;
rollback;

\echo '   ok'
