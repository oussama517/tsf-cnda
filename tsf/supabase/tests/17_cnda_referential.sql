\echo '-- 17 : référentiel de recette CNDA (mémento du cahier de test v03.00.00)'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le mémento du cahier de test est un tableau de valeurs opposables : un numéro
-- d'ADS transposé, une caisse de rattachement erronée ou un rang de naissance
-- oublié ne se voient pas à l'écran et ne se manifestent qu'au rejet, des jours
-- plus tard. Chaque assertion ci-dessous recopie une case de ce tableau.
--
-- L'ADS mérite une attention particulière : c'est d'elle que le moteur tire le
-- tarif kilométrique (par département), le seuil de trajet seul et les
-- suppléments forfaitaires (par caisse). Une erreur s'y propage à tous les
-- montants du cas.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_company public.companies;
  v_vehicle public.vehicles;
  v_presc   public.prescribers;
  v_patient public.patients;
  v_fund    public.health_funds;
begin
  -- --- La société présentée à la conformité --------------------------------
  select * into v_company from public.companies limit 1;

  assert v_company.name = 'TAXIS CNDA',
    format('Raison sociale attendue TAXIS CNDA, obtenue %s.', v_company.name);
  -- Numéro de facturation attribué par le CNDA, plan de tests révision 6.
  assert v_company.am_number = '992521013',
    format('Numéro de facturation attendu 992521013, obtenu %s.', v_company.am_number);
  assert v_company.city = 'Grenoble' and v_company.postal_code = '38000',
    'La société de recette doit être domiciliée à Grenoble : les cas papier impriment cette adresse.';

  -- Volet technique § 1.2.4 : la zone de message du type 000 porte le nom du
  -- logiciel ET son numéro de version complet. « TSF » seul rendrait les flux
  -- non identifiables par le CNDA.
  assert v_company.b2_software_name = 'TSF 1.0',
    format('Zone de message attendue « TSF 1.0 », obtenue « %s ».', v_company.b2_software_name);

  -- Consignes du cahier : « Dans le cadre des tests CNDA, le centre
  -- informatique doit être valorisé "000" ».
  assert v_company.b2_centre_informatique = '000',
    format('Centre informatique attendu 000, obtenu %s.', v_company.b2_centre_informatique);

  -- Le numéro générique ne doit jamais partir en production : le mode test
  -- reste donc armé tant que le CNDA n'a pas délivré de certificat.
  assert v_company.b2_agreement_number = 'TESTCNDA0100',
    format('Numéro d''agrément attendu TESTCNDA0100, obtenu %s.', v_company.b2_agreement_number);
  assert v_company.b2_test_mode,
    'Le mode test doit rester armé tant que TESTCNDA0100 est le numéro d''agrément.';

  -- Destinataire unique des flux de test, volet technique § 1.2.3.
  assert v_company.b2_settings ->> 'destinataire' = '01348',
    'Les flux de test s''adressent tous à 01348.';
  assert v_company.b2_settings ->> 'specialite_ps' = '56',
    'Spécialité 56 du mémento absente.';
  assert v_company.b2_settings ->> 'caisse_rattachement' = '381',
    'Caisse de rattachement 381 du mémento absente.';

  -- --- Les six véhicules et leurs autorisations de stationnement -----------
  assert (select count(*) from public.vehicles) = 6,
    format('Six véhicules attendus au mémento, %s trouvés.',
           (select count(*) from public.vehicles));

  select * into v_vehicle from public.vehicles where registration = 'AD-001-EF';
  assert v_vehicle.ads_number = '381851' and v_vehicle.ads_insee = '38185'
     and v_vehicle.ads_department = '38' and v_vehicle.ads_local_organisme = '381',
    'ADS de AD-001-EF (Grenoble) incorrecte.';

  -- Le cahier écrit « COMMUNE d''ADS 38035 » aux cas 05 à 14. Le mémento donne
  -- 38053 pour Bourgoin-Jallieu : c'est une transposition de chiffres dans le
  -- PDF. La commune vient du référentiel, jamais d'une saisie de trajet.
  select * into v_vehicle from public.vehicles where registration = 'AD-002-FG';
  assert v_vehicle.ads_number = '380531' and v_vehicle.ads_insee = '38053',
    'ADS de AD-002-FG (Bourgoin-Jallieu) incorrecte : attention à 38053, et non 38035.';

  -- Valence relève de la caisse 261, dont le seuil de trajet seul est 30 km et
  -- non 33. C'est tout l'objet du cas 15 Bis.
  select * into v_vehicle from public.vehicles where registration = 'CD-007-KL';
  assert v_vehicle.ads_number = '263625' and v_vehicle.ads_insee = '26362'
     and v_vehicle.ads_department = '26' and v_vehicle.ads_local_organisme = '261',
    'ADS de CD-007-KL (Valence) incorrecte.';

  select * into v_vehicle from public.vehicles where registration = 'BC-006-JK';
  assert v_vehicle.ads_department = '69' and v_vehicle.ads_local_organisme = '691',
    'ADS de BC-006-JK (Lyon) incorrecte.';

  -- --- Le conducteur unique du cahier --------------------------------------
  assert (select count(*) from public.drivers) = 1,
    'Le mémento ne connaît qu''un conducteur.';
  assert exists (select 1 from public.drivers
                 where last_name = 'MARTIN' and first_name = 'Jean'),
    'Le conducteur MARTIN Jean est absent : tous les trajets du cahier le citent.';

  -- --- Le prescripteur ------------------------------------------------------
  select * into v_presc from public.prescribers limit 1;
  assert v_presc.last_name = 'GENE' and v_presc.first_name = 'Alain',
    'Le prescripteur du cahier v03.00.00 (consignes et mémento) est GENE Alain.';
  assert v_presc.am_number = '991005000',
    format('Numéro AM prescripteur attendu 991005000, obtenu %s.', v_presc.am_number);
  -- RPPS corrigé par la révision 020101 du cahier : sa clé avait changé.
  assert v_presc.rpps = '11111119910',
    format('RPPS attendu 11111119910, obtenu %s.', v_presc.rpps);
  assert v_presc.specialty = '01',
    format('Spécialité prescripteur attendue 01, obtenue « %s ».', v_presc.specialty);
  -- SIRET fourni par le plan de tests personnalisé, et par lui seul.
  assert v_presc.structure_identifier = '77777777201212'
     and v_presc.structure_identifier_kind = 'siret',
    'Le SIRET de la structure du prescripteur est celui du plan de tests.';

  -- --- Les trois bénéficiaires ---------------------------------------------
  assert (select count(*) from public.patients) = 3,
    format('Trois bénéficiaires attendus, %s trouvés.',
           (select count(*) from public.patients));

  -- app.guard_nir() vérifie la clé de contrôle au modulo 97 : que ces trois
  -- NIR soient stockés prouve que la lecture du cahier est exacte.
  select * into v_patient from public.patients where first_name = 'CINQUANTB';
  assert v_patient.nir = '179026322041703' and v_patient.birth_date = date '1979-02-01',
    'Bénéficiaire CINQUANTB : NIR ou date de naissance incorrects.';
  assert v_patient.insurance_nature = '10',
    'CINQUANTB relève de la maladie.';

  select * into v_patient from public.patients where first_name = 'ONZE';
  assert v_patient.nir = '275122622007501' and v_patient.birth_date = date '1975-12-21',
    'Bénéficiaire ONZE : NIR ou date de naissance incorrects.';

  -- Cas 16 : maternité, et non maladie. Le code 30 change la nature
  -- d'assurance portée par le type 2.
  select * into v_patient from public.patients where first_name = 'DEUX';
  assert v_patient.nir = '274032622005622' and v_patient.birth_date = date '1974-03-15',
    'Bénéficiaire DEUX : NIR ou date de naissance incorrects.';
  assert v_patient.insurance_nature = '30',
    format('Le cas 16 exige la maternité (30), la fiche porte %s.', v_patient.insurance_nature);

  -- « Pour les besoins des tests, le rang de naissance est valorisé à 1 ».
  assert not exists (select 1 from public.patients where birth_rank is distinct from 1),
    'Le rang de naissance vaut 1 pour tous les bénéficiaires du cahier.';

  -- Nom du centre de paiement à porter sur les factures papier.
  assert not exists (select 1 from public.patients where payment_center <> 'CNDA TESTS'),
    'Le centre de paiement des cas papier est « CNDA TESTS ».';

  -- --- La caisse débitrice --------------------------------------------------
  select * into v_fund from public.health_funds limit 1;
  assert v_fund.grand_regime = '01' and v_fund.caisse = '348' and v_fund.centre = '9881',
    'Régime Caisse Centre Type 2013 489 881 du mémento absent.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Les deux sociétés ne se voient pas.
--
-- La recette CNDA cohabite avec la démonstration parisienne dans la même base.
-- Si la RLS laissait fuir l'une dans l'autre, un lot de conformité pourrait
-- emporter une facture de démonstration — et le CNDA rejetterait le dépôt.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
begin
  assert (select count(*) from public.companies) = 1,
    'La société de recette ne doit voir qu''elle-même.';
  assert not exists (select 1 from public.vehicles where registration = 'AB-123-CD'),
    'Les véhicules de la démonstration ne doivent pas être visibles depuis la recette CNDA.';
  assert not exists (select 1 from public.invoices),
    'La recette CNDA ne pré-charge aucune facture : les consignes du cahier imposent la saisie en direct.';
  assert not exists (select 1 from public.transport_jobs),
    'La recette CNDA ne pré-charge aucun transport : seules les fiches patients et prescripteurs sont autorisées.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Et réciproquement : la démonstration ignore la recette.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
begin
  assert not exists (select 1 from public.companies where name = 'TAXIS CNDA'),
    'La société de recette ne doit pas être visible depuis la démonstration.';
  assert not exists (select 1 from public.vehicles where registration like 'AD-%'),
    'Les véhicules du mémento ne doivent pas être visibles depuis la démonstration.';
end
$$;

reset role;
rollback;

\echo '   ok'
