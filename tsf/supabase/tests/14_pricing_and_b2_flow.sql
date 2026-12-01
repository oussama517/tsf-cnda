\echo '-- 14 : moteur tarifaire, actes traceurs et fichier B2'

-- ---------------------------------------------------------------------------
-- Résolution du barème : du plus spécifique au plus général.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_on constant date := date '2026-06-15';
begin
  -- Le mémento CNDA : 30 km pour la caisse 261, 33 pour la 381, 35 pour la 691.
  -- Un seuil écrit en dur produirait des factures fausses hors de sa zone.
  assert app.tariff_numeric('seuil_trajet_seul_km', '381', '38', v_on) = 33,
    'Le seuil de trajet seul de la CPAM de l''Isère n''est pas 33 km.';
  assert app.tariff_numeric('seuil_trajet_seul_km', '691', '69', v_on) = 35,
    'Le seuil de trajet seul du Rhône n''est pas 35 km.';
  -- Caisse inconnue : le minimum national prend le relais.
  assert app.tariff_numeric('seuil_trajet_seul_km', '999', '99', v_on) = 30,
    'Le repli national du seuil de trajet seul ne fonctionne pas.';

  -- Le tarif kilométrique dépend du DÉPARTEMENT d'ADS, pas de la caisse.
  assert app.tariff_cents('tarif_km', '691', '69', v_on) = 107,
    'Le tarif kilométrique du Rhône est incorrect.';
  assert app.tariff_cents('tarif_km', '691', '42', v_on) = 108,
    'Le tarif kilométrique suit la caisse au lieu du département.';

  -- Les deux départements que le cahier de test met en jeu, relevés dans
  -- l'annexe 2 de la convention-cadre du 29/07/2025. Vingt et un cas sur
  -- vingt-sept en dépendent : une erreur ici les fait tous échouer à l'examen.
  assert app.tariff_cents('tarif_km', '381', '38', v_on) = 122,
    format('Tarif kilométrique de l''Isère attendu 122, obtenu %s.',
           app.tariff_cents('tarif_km', '381', '38', v_on));
  assert app.tariff_cents('tarif_km', '261', '26', v_on) = 116,
    format('Tarif kilométrique de la Drôme attendu 116, obtenu %s.',
           app.tariff_cents('tarif_km', '261', '26', v_on));

  -- Le forfait est national et ne dépend d'aucune portée locale.
  assert app.tariff_cents('forfait_fx1', '381', '38', v_on) = 1300,
    'Le forfait FX1 national n''est pas résolu.';
  assert app.tariff_cents('forfait_fx2', null, null, v_on) = 2800,
    'Le forfait FX2 national n''est pas résolu.';

  -- Le barème DOIT couvrir la période des cas de test, tous datés de juillet
  -- 2025. Sans cela `app.tariff_parameter()` ne renvoie rien et le moteur
  -- retombe silencieusement sur ses valeurs de repli : le référentiel serait
  -- juste et inutilisé, ce qui ne se voit nulle part.
  assert app.tariff_cents('forfait_fx1', null, null, date '2025-07-01') = 1300,
    'Le barème ne couvre pas le 01/07/2025, date de tous les cas du cahier.';
  assert app.tariff_cents('tarif_km', '381', '38', date '2025-07-01') = 122,
    'Le tarif kilométrique de l''Isère ne couvre pas la période des cas de test.';

  -- Avant la date d'effet, rien ne s'applique.
  assert app.tariff_cents('forfait_fx1', null, null, date '2025-06-30') is null,
    'Un barème s''applique avant sa date d''effet.';
end
$$;

reset role;
rollback;

-- Un paramètre historisé ne se réécrit pas : § 2.7 du cahier de test CNDA.
begin;
do $$
begin
  assert test.raises(
    $q$update public.tariff_parameters set value_cents = 1 where parameter_key = 'forfait_fx1'$q$,
    'parameter_historised'
  ), 'Un paramètre conventionnel en vigueur a pu être modifié.';
  assert test.raises(
    $q$delete from public.tariff_parameters where parameter_key = 'forfait_fx1'$q$,
    'parameter_historised'
  ), 'Un paramètre conventionnel en vigueur a pu être supprimé.';
end
$$;
rollback;

-- Le référentiel n'est écrit par aucun rôle applicatif : § 9.1 du CDC.
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;
do $$
begin
  assert test.raises($q$
    insert into public.tariff_parameters (scope, scope_value, parameter_key, value_cents, effective_from)
    values ('national', '', 'forfait_fx1', 9999, current_date + 1)
  $q$), 'Un administrateur de société a pu écrire dans le référentiel conventionnel.';
  assert (select count(*) from public.tariff_parameters) > 0,
    'Le référentiel doit rester lisible par tous les membres.';
end
$$;
reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Calcul par trajet : majorations, abattements, distance couverte.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_leg1 constant uuid := '50000000-0000-0000-0000-000000000002';
  v_day  date := (now() at time zone 'Europe/Paris')::date;
  r      record;
begin
  -- Un JOUR ORDINAIRE, et non « aujourd'hui ».
  --
  -- La convention taxi majore le samedi dès 12 heures, le dimanche et les jours
  -- fériés. Éprouver la majoration de nuit l'un de ces jours revenait à
  -- comparer « nuit » à « férié » : le test tombait trois jours sur sept, pour
  -- une raison étrangère au code. On recule donc jusqu'au premier jour non
  -- majoré. Le samedi n'y figurait pas tant que le moteur l'ignorait.
  while extract(dow from v_day) in (0, 6) or app.is_french_holiday(v_day, '75') loop
    v_day := v_day - 1;
  end loop;

  -- Trajet de jour, 12,4 km, département 75 à 1,10 € : le forfait couvre 4 km,
  -- 8,4 km restent à 1,10 € soit 9,24 €.
  update public.transport_jobs
     set departure_at = ((v_day + time '09:00') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '09:30') at time zone 'Europe/Paris'),
         passenger_count = 1, is_solo_long_distance = false,
         empty_leg_hospitalisation = false, local_supplement_code = null,
         toll_cents = 0, is_tpmr = false, distance_km = 12.4
   where id = c_leg1;

  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.surcharge = 'aucune', format('Contexte attendu « aucune », obtenu %s.', r.surcharge);
  assert r.forfait_cents = 1300, format('Forfait attendu 1300, obtenu %s.', r.forfait_cents);
  assert r.km_cents = 924, format('Kilométrique attendu 924, obtenu %s.', r.km_cents);

  -- Majoration de nuit : 50 % sur le forfait et le kilométrique.
  update public.transport_jobs
     set departure_at = ((v_day + time '22:00') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '22:30') at time zone 'Europe/Paris')
   where id = c_leg1;
  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.surcharge = 'nuit', format('Contexte attendu « nuit », obtenu %s.', r.surcharge);
  assert r.forfait_cents = 1950, format('Forfait majoré attendu 1950, obtenu %s.', r.forfait_cents);
  assert r.km_cents = 1386, format('Kilométrique majoré attendu 1386, obtenu %s.', r.km_cents);

  -- Règle de majorité de durée : un trajet 19 h 30 – 20 h 10 reste de jour,
  -- puisque trente de ses quarante minutes précèdent 20 h.
  update public.transport_jobs
     set departure_at = ((v_day + time '19:30') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '20:10') at time zone 'Europe/Paris')
   where id = c_leg1;
  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.surcharge = 'aucune',
    format('La règle de majorité de durée n''est pas appliquée : %s.', r.surcharge);

  -- Jour férié : le 1er janvier l'emporte sur la plage de nuit.
  update public.transport_jobs
     set departure_at = (date '2027-01-01' + time '22:00') at time zone 'Europe/Paris',
         arrival_at   = (date '2027-01-01' + time '22:30') at time zone 'Europe/Paris'
   where id = c_leg1;
  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.surcharge = 'ferie',
    format('Le 1er janvier devrait être férié, obtenu %s.', r.surcharge);

  -- Pâques est calculée, jamais tabulée : le lundi de Pâques 2027 tombe le 29
  -- mars, et l'Ascension le 6 mai.
  assert app.easter_sunday(2027) = date '2027-03-28',
    format('Pâques 2027 mal calculée : %s.', app.easter_sunday(2027));
  assert app.is_french_holiday(date '2027-03-29'), 'Le lundi de Pâques n''est pas férié.';
  assert app.is_french_holiday(date '2027-05-06'), 'L''Ascension n''est pas fériée.';
  assert not app.is_french_holiday(date '2027-03-26'), 'Le Vendredi saint est férié hors Alsace-Moselle.';
  assert app.is_french_holiday(date '2027-03-26', '57'), 'Le Vendredi saint n''est pas férié en Moselle.';
  assert app.is_french_holiday(date '2027-12-26', '67'), 'Le 26 décembre n''est pas férié en Alsace.';

  -- Abattement de transport partagé : 23 % à deux patients.
  update public.transport_jobs
     set departure_at = ((v_day + time '09:00') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '09:30') at time zone 'Europe/Paris'),
         passenger_count = 2
   where id = c_leg1;
  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.abatement_pct = 0.23, format('Abattement attendu 0,23, obtenu %s.', r.abatement_pct);
  assert r.forfait_cents = 1001, format('Forfait abattu attendu 1001, obtenu %s.', r.forfait_cents);

  -- Trajet seul au-delà du seuil : son taux remplace celui du nombre de
  -- patients, comme AB0 remplace AB2/AB3/AB4.
  update public.transport_jobs set is_solo_long_distance = true where id = c_leg1;
  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.abatement_pct = 0.05,
    format('Le trajet seul devrait porter 5 %%, obtenu %s.', r.abatement_pct);

  -- Péage et TPMR échappent aux majorations comme aux abattements.
  update public.transport_jobs
     set is_solo_long_distance = false, passenger_count = 2,
         toll_cents = 800, is_tpmr = true,
         departure_at = ((v_day + time '22:00') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '22:30') at time zone 'Europe/Paris')
   where id = c_leg1;
  select * into r from app.trip_pricing(c_leg1, 'fx1');
  assert r.toll_cents = 800, format('Le péage a été majoré ou abattu : %s.', r.toll_cents);
  assert r.tpmr_cents = 3000, format('Le TPMR a été majoré ou abattu : %s.', r.tpmr_cents);
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Ventilation : les parts se recoupent exactement.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  v_base  bigint := 0;
  v_amo   bigint := 0;
  v_amc   bigint := 0;
  v_ass   bigint := 0;
  v_day   date := (now() at time zone 'Europe/Paris')::date;
  r       record;
begin
  -- Le total de référence vaut pour un JOUR ORDINAIRE. Le jeu de
  -- démonstration étant réancré sur le jour courant, un samedi après-midi, un
  -- dimanche ou un férié majorerait légitimement la facture et ferait échouer
  -- un test qui n'éprouve pas la majoration. Les trajets sont donc posés sur un
  -- jour non majoré — la transaction est annulée, le seed n'en garde rien.
  while extract(dow from v_day) in (0, 6) or app.is_french_holiday(v_day, '75') loop
    v_day := v_day - 1;
  end loop;
  update public.transport_jobs j
     set departure_at = ((v_day + (j.departure_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + (j.arrival_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris')
   where j.id = any (app.invoice_transport_ids(c_ready));

  -- Le recoupement est TERNAIRE depuis que la part complémentaire existe :
  -- dépense = part organisme + part complémentaire + part assuré. La facture
  -- de démonstration est en dispense totale avec une mutuelle rattachée, donc
  -- c'est la complémentaire qui porte le ticket modérateur et la part assuré
  -- est nulle.
  for r in select * from public.compute_invoice_pricing(c_ready) loop
    assert r.base_cents = r.organisme_cents + r.amc_cents + r.insured_cents,
      format('La ligne %s ne se recoupe pas : %s <> %s + %s + %s.',
             r.code, r.base_cents, r.organisme_cents, r.amc_cents, r.insured_cents);
    v_base := v_base + r.base_cents;
    v_amo  := v_amo  + r.organisme_cents;
    v_amc  := v_amc  + r.amc_cents;
    v_ass  := v_ass  + r.insured_cents;
  end loop;

  assert v_base = v_amo + v_amc + v_ass,
    format('Les totaux ne se recoupent pas : %s <> %s + %s + %s.',
           v_base, v_amo, v_amc, v_ass);
  assert v_base = 8668, format('Total attendu 8668 centimes, obtenu %s.', v_base);
  assert v_ass = 0,
    format('En dispense totale avec mutuelle, la part assuré doit être nulle, obtenue %s.', v_ass);
  assert v_amc = v_base - v_amo,
    format('La complémentaire doit porter tout le ticket modérateur : %s attendu, %s obtenu.',
           v_base - v_amo, v_amc);

  -- Un compartiment nul ne porte pas d'acte : le CDC ne déclenche KXN, SX1,
  -- PEA et TMR que sur un montant non nul.
  assert not exists (select 1 from public.compute_invoice_pricing(c_ready) where base_cents = 0),
    'Un compartiment nul a produit un acte.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Actes traceurs.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_leg1  constant uuid := '50000000-0000-0000-0000-000000000002';
  v_day   date := (now() at time zone 'Europe/Paris')::date;
  v_codes text[];
begin
  -- Un dimanche est majoré au même titre qu'un férié : les actes traceurs
  -- NXF apparaîtraient alors sans qu'on les ait demandés.
  while extract(dow from v_day) in (0, 6) or app.is_french_holiday(v_day, '75') loop
    v_day := v_day - 1;
  end loop;
  update public.transport_jobs j
     set departure_at = ((v_day + (j.departure_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + (j.arrival_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris')
   where j.id = any (app.invoice_transport_ids(c_ready));

  -- Trajets de jour, un patient : aucun contexte à décrire.
  assert (select count(*) from public.b2_tracer_acts(c_ready)) = 0,
    'Des traceurs sont émis pour un trajet sans contexte particulier.';

  -- Nuit et retour à vide lié à une hospitalisation.
  update public.transport_jobs
     set departure_at = ((v_day + time '22:00') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '22:30') at time zone 'Europe/Paris'),
         empty_leg_hospitalisation = true
   where id = c_leg1;

  select array_agg(code order by rank) into v_codes from public.b2_tracer_acts(c_ready);
  assert v_codes = array['NXN', 'RX1'],
    format('Traceurs attendus NXN puis RX1, obtenu %s.', v_codes);

  -- Transport partagé à trois : AB3.
  update public.transport_jobs set passenger_count = 3 where id = c_leg1;
  select array_agg(code order by rank) into v_codes from public.b2_tracer_acts(c_ready);
  assert v_codes @> array['AB3'], format('AB3 attendu, obtenu %s.', v_codes);

  -- Trajet seul au-delà du seuil : AB0 seul, sans AB2/AB3/AB4.
  update public.transport_jobs set is_solo_long_distance = true where id = c_leg1;
  select array_agg(code order by rank) into v_codes from public.b2_tracer_acts(c_ready);
  assert v_codes @> array['AB0'] and not (v_codes @> array['AB3']),
    format('AB0 doit exclure AB3, obtenu %s.', v_codes);

  -- Refus du transport partagé : TPR en dernier, et aucun acte AB*.
  update public.transport_attestations set shared_transport_refused = true
   where transport_job_id = any (app.invoice_transport_ids(c_ready));
  select array_agg(code order by rank) into v_codes from public.b2_tracer_acts(c_ready);
  assert v_codes[array_length(v_codes, 1)] = 'TPR',
    format('TPR doit être le dernier acte, obtenu %s.', v_codes);
  assert not (v_codes && array['AB0', 'AB2', 'AB3', 'AB4']),
    format('TPR est incompatible avec les actes AB*, obtenu %s.', v_codes);

  -- Un même code n'apparaît jamais deux fois : les quantités sont agrégées.
  assert (select count(*) = count(distinct code) from public.b2_tracer_acts(c_ready)),
    'Un code traceur apparaît plusieurs fois.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Plan des enregistrements et fichier B2.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  v_batch public.transmission_batches;
  v_file  public.transmission_files;
  v_again public.transmission_files;
  v_bad   integer;
  v_types text[];
  v_day   date := (now() at time zone 'Europe/Paris')::date;
begin
  -- La base de la stack est persistante : un lot a pu y être laissé par une
  -- exécution précédente, notamment par les tests d'intégration iOS. On libère
  -- la facture avant de mesurer, sinon le test dépendrait de son passé.
  delete from public.transmission_batch_invoices where invoice_id = c_ready;

  -- Le fichier attendu compte quinze enregistrements et 8668 centimes, ce qui
  -- suppose un JOUR ORDINAIRE : un samedi après-midi, un dimanche ou un férié
  -- ajouterait l'acte traceur NXF et majorerait les montants. La transaction
  -- étant annulée, le seed n'en garde rien.
  while extract(dow from v_day) in (0, 6) or app.is_french_holiday(v_day, '75') loop
    v_day := v_day - 1;
  end loop;
  update public.transport_jobs j
     set departure_at = ((v_day + (j.departure_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + (j.arrival_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris')
   where j.id = any (app.invoice_transport_ids(c_ready));

  -- Un champ déduit ne doit jamais écraser un champ confirmé.
  assert (select count(*) from public.b2_layout_overlaps()) = 0,
    'Deux champs du plan B2 se chevauchent.';
  -- Les 176 positions sont désormais lues dans la norme, aucune n'est déduite.
  assert (select count(*) from public.b2_field_layout where not confirmed) = 0,
    'Une position du plan B2 est encore déduite alors que la norme est lue.';
  -- Ce qui reste à confirmer — des constantes de norme, plus des positions —
  -- doit rester visible, et non se fondre dans le reste.
  assert (select count(*) from public.b2_layout_gaps()) > 0,
    'Le plan prétend être complet alors que des constantes restent à confirmer.';

  perform public.validate_invoice(c_ready);
  v_batch := public.create_transmission_batch(array[c_ready]::uuid[]);

  -- Un lot ne part pas sans son fichier : le marquer envoyé laisserait croire à
  -- une transmission qui n'a pas eu lieu.
  assert test.raises(
    format($q$select public.set_transmission_batch_status('%s', 'envoye')$q$, v_batch.id),
    'b2_file_missing'
  ), 'Un lot sans fichier B2 a pu être marqué envoyé.';

  v_file := public.build_b2_file(v_batch.id);

  -- Chaque enregistrement fait exactement 128 caractères.
  select count(*) into v_bad from public.b2_flow(v_batch.id) f where length(f.content) <> 128;
  assert v_bad = 0, format('%s enregistrement(s) B2 ne font pas 128 caractères.', v_bad);

  -- Structure de l'Annexe 29 pour le taxi :
  --   000 → 1 → [ 2 → 2E → 4A → 4T → n×4U → 0..n×4 → 5 ] → 6 → 999
  select array_agg(distinct record_type) into v_types from public.b2_flow(v_batch.id);
  assert v_types @> array['000', '1', '2', '2E', '4A', '4T', '4U', '4', '5', '6', '999'],
    format('Types d''enregistrement manquants : %s.', v_types);

  -- L'en-tête de lot précède toute facture et le pied de lot les suit toutes :
  -- un type 6 émis en tête ne comptabiliserait rien.
  assert (select line_number from public.b2_flow(v_batch.id) where record_type = '1') = 2,
    'L''en-tête de lot n''est pas le deuxième enregistrement.';
  assert (select line_number from public.b2_flow(v_batch.id) where record_type = '6')
       = (select max(line_number) - 1 from public.b2_flow(v_batch.id)),
    'Le pied de lot n''est pas l''avant-dernier enregistrement.';

  -- Le type d'enregistrement tient sur UN caractère, sauf aux bornes du
  -- fichier. C'est le complément en position 36 qui distingue 4A de 4T et 4U ;
  -- écrire « 4U » en positions 1-2 décalerait tout le reste.
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type not in ('000', '999')
      and substring(f.content from 1 for 1) <> substring(f.record_type from 1 for 1)
  ), 'Un enregistrement ne porte pas son type en position 1.';
  assert (select substring(content from 36 for 1) from public.b2_flow(v_batch.id)
          where record_type = '4A') = 'A',
    'Le complément de type du 4A n''est pas en position 36.';

  -- Code accord préalable (type 4 / 4A, pos 50) = 9 « acte non soumis à accord
  -- préalable » : les transports taxi des cas CNDA ne sont pas soumis à entente
  -- préalable. Sans ce 9, la zone numérique repartait à 0, ce qui rendait la
  -- date de demande (pos 44-49) obligatoire côté central — elle était vide, d'où
  -- le rejet NOEMIE 0021 « ABSENCE DATE ENVOI ENTENTE PREAL. ».
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 50 for 1) <> '9'
  ), 'Une ligne acte (type 4 ou 4A) ne porte pas le code accord préalable 9.';
  -- Avec le code 9, la date de demande (44-49) est facultative et n'est pas
  -- servie : aucune date n'est inventée. Zone numérique non servie = 000000
  -- (norme § 27), comme sur les 115 lignes 4/4A de l'Annexe 30.
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 44 for 6) <> '000000'
  ), 'La date d''accord préalable (type 4 pos 44-49) devrait valoir 000000 pour un acte non soumis.';

  -- Zone tarif (64-65) et spécialité (66-67) de l'exécutant : numériques et
  -- facultatives, servies seulement pour un salarié de l'exécutant. Non
  -- servies, elles valent 00 (norme B2 § 27) ; à blanc, le central rejetait
  -- 0750 « ZONE TARIF EXEC. NON NUMERIQUE » et 0740 « SPECIALITE EXEC. NON
  -- NUMERIQUE » (RSP 900 du 21/10/2026).
  -- Valeur de référence : l'Annexe 30 (CNAM, 26/09/2025) porte 00 et 00 sur ses
  -- 115 lignes 4/4A d'exemple, pour une société de spécialité 56 — le 56 ne va
  -- PAS en 66-67.
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 64 for 2) !~ '^[0-9]{2}$'
  ), 'Zone tarif de l''exécutant (type 4/4A pos 64-65) non strictement numérique : rejet 0750.';
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 66 for 2) !~ '^[0-9]{2}$'
  ), 'Spécialité de l''exécutant (type 4/4A pos 66-67) non strictement numérique : rejet 0740.';
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 64 for 4) <> '0000'
  ), 'Une ligne acte (type 4 ou 4A) ne porte pas 00/00 en zone tarif et spécialité de l''exécutant (64-67).';
  -- Le gabarit doit déclarer les deux zones en numérique, aux bonnes positions,
  -- sinon b2_set ne les complète pas de zéros.
  assert (select count(*) from public.b2_field_layout
          where record_type in ('4', '4A') and kind = 'N' and length = 2
            and ((field_key = 'zone_tarif_executant' and start_pos = 64)
              or (field_key = 'specialite_executant' and start_pos = 66))) = 4,
    'Gabarit B2 : zone_tarif_executant (64, N2) et specialite_executant (66, N2) attendus pour 4 et 4A.';

  -- Séquence (37-38) des lignes 4 et 4A : « toujours à zéro » (norme B2, type 4).
  -- À blanc, le central rejetait 9060 « NUMERO DE SEQUENCE NON NUMERIQUE »
  -- (RSP 900 du 23/10/2026). L'Annexe 30 porte 00 sur ses 115 lignes 4/4A.
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 37 for 2) !~ '^[0-9]{2}$'
  ), 'Séquence (type 4/4A pos 37-38) non strictement numérique : rejet 9060.';
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 37 for 2) <> '00'
  ), 'Séquence (type 4/4A pos 37-38) différente de 00.';
  assert (select count(*) from public.b2_field_layout
          where record_type in ('4', '4A') and field_key = 'sequence'
            and start_pos = 37 and length = 2 and kind = 'N') = 2,
    'Gabarit B2 : sequence (37, N2) attendue pour 4 et 4A.';

  -- Conformité aux annexes taxis (audit du 23/10/2026 contre l'Annexe 30).
  -- A. Type 2, complément du type (36) = A (norme : obligatoire, lettre A).
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '2' and substring(f.content from 36 for 1) <> 'A'
  ), 'Type 2 : le complément du type (pos 36) doit valoir A.';
  -- B. Code lieu (121) = 1 sur toutes les lignes 4/4A (« Transports : valeur 1 »).
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 121 for 1) <> '1'
  ), 'Ligne acte : le code lieu (pos 121) doit valoir 1 pour un transport.';
  -- C. 4T : série, hospitalisation, longue distance (46-48), type de forfait (50)
  --    et positions 51 à 123 à zéro (Annexe 29 du 21/07/2021, règle 4T_001).
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '4T'
      and (substring(f.content from 46 for 3) <> '000'
           or substring(f.content from 50 for 74) !~ '^0{74}$')
  ), 'Type 4T : toutes les zones de valorisation (46-48, 50-123) doivent être à zéro.';
  -- D. 4U : abattement et km facturés (101-112) à zéro ; 117, 118 et 125 à blanc.
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '4U'
      and (substring(f.content from 101 for 12) !~ '^0{12}$'
           or substring(f.content from 117 for 2) <> '  '
           or substring(f.content from 125 for 1) <> ' ')
  ), 'Type 4U : 101-112 à zéro, distancier/certification (117-118) et période (125) à blanc.';
  -- E. Date d'accord préalable déclarée au gabarit (sinon elle partirait à blanc).
  assert (select count(*) from public.b2_field_layout
          where record_type in ('4', '4A') and field_key = 'date_accord_prealable'
            and start_pos = 44 and length = 6 and kind = 'N') = 2,
    'Gabarit B2 : date_accord_prealable (44, N6) attendue pour 4 et 4A.';

  -- Les zones numériques se complètent par des zéros, jamais par des blancs :
  -- l'Annexe 29 l'écrit une seconde fois pour le taxi.
  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    join public.b2_field_layout l on l.record_type = f.record_type
    where l.kind = 'N' and substring(f.content from l.start_pos for l.length) ~ ' '
  ), 'Une zone numérique du fichier B2 contient un blanc.';

  -- Le pied de lot doit retomber sur les types 5, au centime : un écart d'un
  -- centime fait rejeter le lot entier par le serveur Frontal.
  assert (select substring(content from 25 for 9) from public.b2_flow(v_batch.id)
          where record_type = '6') = '000008668',
    'Le total du pied de lot ne correspond pas aux factures.';
  -- Pied de lot, « nombre de lignes actes » (pos 14-17) — norme B2 juin 2007,
  -- type 6 : type 3, 4, 4A UNIQUEMENT. Le lot porte 1×4A et 4×4 = 5 lignes
  -- actes ; le complément 4T et les 2 détails transport 4U n'en sont pas.
  assert (select substring(content from 14 for 4) from public.b2_flow(v_batch.id)
          where record_type = '6') = '0005',
    'Le pied de lot ne dénombre pas les cinq lignes actes (type 4 et 4A, hors 4T/4U).';
  -- Pied de lot, « comptabilisation des enregistrements de type 2 » (pos 18-21)
  -- — norme B2 juin 2007, type 6 : famille 2, 2A, 2B, 2C, 2E, 2M, 2P, 2S. Le lot
  -- porte 1×type 2 et 1×2E = 2. C'est ce compteur (2E oublié) qui a fait rejeter
  -- le témoin LOT-2026-027 par le central du CNDA.
  assert (select substring(content from 18 for 4) from public.b2_flow(v_batch.id)
          where record_type = '6') = '0002',
    'La comptabilisation des enregistrements de type 2 du pied de lot n''inclut pas le 2E.';
  -- Type 5, « nombre d'enregistrements de type 4 » (pos 39-41) — norme B2 juin
  -- 2007, type 5 : TOUS les type 4 quel que soit le complément (4A+4T+4U+4 = 8).
  -- Ce comptage-là diffère volontairement de celui du type 6.
  assert (select substring(content from 39 for 3) from public.b2_flow(v_batch.id)
          where record_type = '5') = '008',
    'Le type 5 ne dénombre pas tous les enregistrements de type 4 (tous compléments).';

  -- Le volume porté par le 999 compte le 999 lui-même.
  assert (select substring(content from 56 for 8) from public.b2_flow(v_batch.id)
          where record_type = '999')
       = lpad((select count(*) from public.b2_flow(v_batch.id))::text, 8, '0'),
    'Le volume déclaré par le type 999 ne correspond pas au fichier.';

  -- Le dénombrement du 4A est le nombre de 4U qui suivent : c'est par lui que
  -- le destinataire vérifie qu'aucun trajet ne manque.
  assert (select substring(content from 87 for 2) from public.b2_flow(v_batch.id)
          where record_type = '4A')
       = lpad((select count(*) from public.b2_flow(v_batch.id) where record_type = '4U')::text, 2, '0'),
    'Le dénombrement du 4A ne suit pas le nombre de trajets.';

  -- Le numéro de facture survit au cadrage : « F-2026-090 » ne tient pas dans
  -- neuf caractères alphanumériques, il est donc cadré à droite sur ses chiffres.
  assert exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '2' and substring(f.content from 27 for 9) = '002026090'
  ), 'Le numéro de facture n''est pas correctement porté par le type 2.';

  -- Le total du type 5 est celui des lignes, au centime.
  assert exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '5' and substring(f.content from 58 for 8) = '00008668'
  ), 'Le total du type 5 ne correspond pas aux lignes de tarification.';

  -- Un 4U par trajet, dans l'ordre chronologique.
  assert (select count(*) from public.b2_flow(v_batch.id) where record_type = '4U') = 2,
    'Le nombre d''enregistrements 4U ne correspond pas au nombre de trajets.';

  -- Idempotence : un lot n'a qu'un fichier, sinon l'empreinte transmise et
  -- l'empreinte conservée divergeraient.
  v_again := public.build_b2_file(v_batch.id);
  assert v_again.id = v_file.id, 'Un second fichier a été produit pour le même lot.';
  assert v_again.sha256 = v_file.sha256, 'L''empreinte du fichier n''est pas stable.';
  assert v_file.record_count = 15,
    format('15 enregistrements attendus, obtenu %s.', v_file.record_count);
  assert v_file.total_cents = 8668, 'Le total du fichier ne suit pas les lignes.';
  assert v_file.is_test, 'Le fichier de démonstration devrait être marqué de test.';

  -- Le fichier produit, le lot peut partir.
  v_batch := public.set_transmission_batch_status(v_batch.id, 'envoye');
  assert v_batch.status = 'envoye',
    'Un lot muni de son fichier n''a pas pu être marqué envoyé.';

  -- Un fichier B2 ne se réécrit pas : il est la preuve de ce qui est parti.
  assert test.raises(format(
    $q$update public.transmission_files set content = 'x' where id = '%s'$q$, v_file.id
  )), 'Un fichier B2 a pu être réécrit.';

  -- Le retour NOEMIE s'accroche au lot sans toucher au fichier.
  perform public.register_noemie_return('N-TEST-001', 'accepte', v_batch.id, null, 'Lot de test');
  assert (select sha256 from public.transmission_files where id = v_file.id) = v_file.sha256,
    'L''intégration d''un retour NOEMIE a modifié le fichier transmis.';
end
$$;

reset role;
rollback;

-- Le numéro générique de test du CNDA ne part jamais en production.
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  v_batch public.transmission_batches;
begin
  delete from public.transmission_batch_invoices where invoice_id = c_ready;
  perform public.validate_invoice(c_ready);
  v_batch := public.create_transmission_batch(array[c_ready]::uuid[]);
  update public.companies set b2_test_mode = false
   where id = '10000000-0000-0000-0000-000000000001';

  assert test.raises(format($q$select public.build_b2_file('%s')$q$, v_batch.id),
                     'test_number_in_production'),
    'Le numéro TESTCNDA0100 a pu être utilisé en production.';
end
$$;
reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Majoration : deux règles distinctes, et non une seule.
--
-- Convention-cadre du 29/07/2025, annexe 2 : la majoration de 50 % s'applique
-- « entre 20 heures et 8 heures, [...] lorsque plus de la moitié du temps de
-- transport en charge est effectué entre 20 heures et 8 heures ; ou un
-- week-end (samedi à compter de 12 heures (heure de prise en charge du
-- patient) et dimanche) ou un jour férié ».
--
-- La nuit se juge donc à la DURÉE, le week-end et le férié à l'HEURE DE PRISE
-- EN CHARGE. Les confondre — ce que faisait la version précédente — laissait le
-- samedi après-midi au tarif de semaine.
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  v_tz constant text := 'Europe/Paris';

begin
  -- --- Les quatre trajets du cas 22 ---------------------------------------
  --
  -- Le cahier les a choisis pour tester la règle de majorité : deux samedis dont un seul
  -- bascule après 20 h, deux dimanches dont un seul est majoritairement avant 8 h. Les quatre
  -- sont majorées, mais le CNDA (CR du 25/11/2026, CDC § 4.3, Annexe 30 cas 17) classe en
  -- « nuit » celles dont la majorité du temps tombe dans la plage de nuit : trajets 2 et 3.

  -- Samedi 05/07 19 h 00 → 20 h 07. Sept minutes après 20 h : minorité de nuit.
  -- L'ancienne fonction rendait « aucune », et le trajet n'était pas majoré.
  assert app.trip_time_context(
           timestamp '2025-07-05 19:00' at time zone v_tz,
           timestamp '2025-07-05 20:07' at time zone v_tz, v_tz, '38') = 'ferie',
    'Samedi 19 h 00 : la prise en charge a lieu un samedi après 12 h, le trajet doit être majoré.';

  -- Samedi 12/07 19 h 50 → 20 h 57. Cinquante-sept minutes après 20 h :
  -- majorité de nuit. L'ancienne fonction rendait « nuit ».
  assert app.trip_time_context(
           timestamp '2025-07-12 19:50' at time zone v_tz,
           timestamp '2025-07-12 20:57' at time zone v_tz, v_tz, '38') = 'nuit',
    'Samedi 19 h 50 : 57 minutes sur 67 en plage de nuit, le trajet est « nuit » et non Dimanche/JF.';

  -- Dimanche 20/07 07 h 00 → 08 h 07, et dimanche 27/07 07 h 50 → 08 h 57.
  assert app.trip_time_context(
           timestamp '2025-07-20 07:00' at time zone v_tz,
           timestamp '2025-07-20 08:07' at time zone v_tz, v_tz, '38') = 'nuit',
    'Dimanche 07 h 00 : 60 minutes sur 67 avant 8 h, le trajet est « nuit ».';
  assert app.trip_time_context(
           timestamp '2025-07-27 07:50' at time zone v_tz,
           timestamp '2025-07-27 08:57' at time zone v_tz, v_tz, '38') = 'ferie',
    'Dimanche 07 h 50 : trajet majoré, quelle que soit la part de nuit.';

  -- --- La borne de midi, des deux côtés -----------------------------------
  assert app.trip_time_context(
           timestamp '2025-07-05 11:00' at time zone v_tz,
           timestamp '2025-07-05 11:30' at time zone v_tz, v_tz, '38') = 'aucune',
    'Samedi 11 h 00 : avant 12 h, aucune majoration.';
  assert app.trip_time_context(
           timestamp '2025-07-05 12:00' at time zone v_tz,
           timestamp '2025-07-05 12:30' at time zone v_tz, v_tz, '38') = 'ferie',
    'Samedi 12 h 00 pile : « à compter de 12 heures » inclut midi.';

  -- --- C'est l'heure de PRISE EN CHARGE qui décide, pas la durée -----------
  --
  -- Un trajet commencé le vendredi soir et achevé le samedi n'est pas un
  -- trajet de week-end ; un trajet commencé le dimanche soir et achevé le lundi
  -- en est un. La règle de majorité de durée donnerait l'inverse une fois sur
  -- deux.
  assert app.trip_time_context(
           timestamp '2025-07-04 23:40' at time zone v_tz,
           timestamp '2025-07-05 00:30' at time zone v_tz, v_tz, '38') = 'nuit',
    'Vendredi 23 h 40 : pris en charge en semaine, c''est la majoration de nuit qui s''applique.';
  assert app.trip_time_context(
           timestamp '2025-07-20 23:40' at time zone v_tz,
           timestamp '2025-07-21 00:30' at time zone v_tz, v_tz, '38') = 'ferie',
    'Dimanche 23 h 40 : pris en charge un dimanche, le trajet reste majoré même s''il finit le lundi.';

  -- --- Les cas ordinaires du cahier ne changent pas -----------------------
  --
  -- Cas 03 : mardi 01/07 en journée. Cas 08 : mardi 01/07 à 20 h. Cas 09 : le
  -- 14 juillet, jour férié tombant un lundi.
  assert app.trip_time_context(
           timestamp '2025-07-01 10:00' at time zone v_tz,
           timestamp '2025-07-01 11:07' at time zone v_tz, v_tz, '38') = 'aucune',
    'Mardi en journée : aucune majoration.';
  assert app.trip_time_context(
           timestamp '2025-07-01 20:00' at time zone v_tz,
           timestamp '2025-07-01 21:21' at time zone v_tz, v_tz, '38') = 'nuit',
    'Mardi 20 h 00 : majoration de nuit, à la majorité de la durée.';
  assert app.trip_time_context(
           timestamp '2025-07-14 10:00' at time zone v_tz,
           timestamp '2025-07-14 11:21' at time zone v_tz, v_tz, '38') = 'ferie',
    'Le 14 juillet est férié : trajet majoré.';
end
$$;

rollback;

-- ---------------------------------------------------------------------------
-- Lignes des actes traceurs dans le fichier B2 (motif 0650).
--
-- CDC taxis nouvelle convention § 3.3.6.2 : prix unitaire (89-95) des actes
-- NXN, NXF, AB0, AB2, AB3, AB4 et RX1 = 0,02 € (« 0000002 ») ; base (96-102)
-- = prix × quantité × coefficient (1,00). Sans prix, le central rejetait 0650
-- « PRIX UNITAIRE ABSENT » (RSP 900 du 23/10/2026, 11 lots sur 20).
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_leg1  constant uuid := '50000000-0000-0000-0000-000000000002';
  v_day   date := (now() at time zone 'Europe/Paris')::date;
  v_batch public.transmission_batches;
  v_tr    integer;
begin
  delete from public.transmission_batch_invoices where invoice_id = c_ready;
  while extract(dow from v_day) in (0, 6) or app.is_french_holiday(v_day, '75') loop
    v_day := v_day - 1;
  end loop;
  update public.transport_jobs j
     set departure_at = ((v_day + (j.departure_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + (j.arrival_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris')
   where j.id = any (app.invoice_transport_ids(c_ready));
  -- Nuit et retour à vide lié à une hospitalisation : traceurs NXN et RX1.
  update public.transport_jobs
     set departure_at = ((v_day + time '22:00') at time zone 'Europe/Paris'),
         arrival_at   = ((v_day + time '22:30') at time zone 'Europe/Paris'),
         empty_leg_hospitalisation = true
   where id = c_leg1;

  perform public.validate_invoice(c_ready);
  v_batch := public.create_transmission_batch(array[c_ready]::uuid[]);
  perform public.build_b2_file(v_batch.id);

  select count(*) into v_tr from public.b2_flow(v_batch.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) in
         ('NXN', 'NXF', 'AB0', 'AB2', 'AB3', 'AB4', 'RX1', 'TPR');
  assert v_tr >= 2, format('Le fichier devait porter les traceurs NXN et RX1, %s ligne(s) trouvée(s).', v_tr);

  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '4'
      and btrim(substring(f.content from 74 for 5)) in ('NXN', 'NXF', 'AB0', 'AB2', 'AB3', 'AB4', 'RX1', 'TPR')
      and substring(f.content from 89 for 7) <> '0000002'
  ), 'Un acte traceur ne porte pas le prix unitaire 0000002 (type 4 pos 89-95) : rejet 0650.';

  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type = '4'
      and btrim(substring(f.content from 74 for 5)) in ('NXN', 'NXF', 'AB0', 'AB2', 'AB3', 'AB4', 'RX1', 'TPR')
      and substring(f.content from 96 for 7)::bigint
          <> substring(f.content from 89 for 7)::bigint * substring(f.content from 79 for 2)::bigint
  ), 'La base d''un acte traceur (96-102) n''est pas prix unitaire × quantité.';

  assert not exists (
    select 1 from public.b2_flow(v_batch.id) f
    where f.record_type in ('4', '4A') and substring(f.content from 37 for 2) <> '00'
  ), 'Séquence (37-38) différente de 00 sur une ligne 4/4A d''un fichier à traceurs.';
end
$$;

reset role;
rollback;

\echo '   ok'
