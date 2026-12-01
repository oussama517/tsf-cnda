-- =============================================================================
-- seed.sql — jeu de démonstration TSF (société A)
--
-- Reproduit les compteurs documentés dans CLAUDE_HANDOFF/CURRENT_STATE.md :
--   8 transports aujourd'hui · 3 à venir · 5 factures à facturer · 1 rejetée.
--
-- IDEMPOTENT : si la société de démonstration existe déjà, le script ne fait
-- rien. C'est la même sémantique que SwiftDataDemoSeedService.seedIfNeeded().
--
-- AUCUN MOT DE PASSE ICI. Le compte demo est créé sans secret ; son mot de passe
-- est posé séparément par supabase/local/10_demo_password.sql, qui le lit dans
-- la variable d'environnement TSF_DEMO_PASSWORD. Voir supabase/README.md.
-- =============================================================================

do $seed$
declare
  -- Identifiants fixes : les tests s'y réfèrent directement.
  c_company  constant uuid := '10000000-0000-0000-0000-000000000001';
  c_admin    constant uuid := '20000000-0000-0000-0000-000000000001';
  c_group    constant uuid := '40000000-0000-0000-0000-000000000001';

  v_tz       constant text := 'Europe/Paris';
  v_today    date;
  v_year     text;
  v_patients uuid[];
  v_job      uuid;
  v_batch44  uuid := '80000000-0000-0000-0000-000000000044';
  v_batch45  uuid := '80000000-0000-0000-0000-000000000045';
  i          integer;

  -- Colonnes de jetons de GoTrue. Elles n'existent pas dans le shim local, et
  -- GoTrue les lit comme des chaînes : laissées à NULL sur un vrai Supabase, la
  -- connexion échoue par « converting NULL to string is unsupported ».
  c_token_columns constant text[] := array[
    'confirmation_token', 'recovery_token', 'email_change',
    'email_change_token_new', 'email_change_token_current',
    'phone_change', 'phone_change_token', 'reauthentication_token'
  ];
  v_user_columns text;
  v_user_values  text;
  v_column       text;
begin
  if exists (select 1 from public.companies where siret = '12345678900012') then
    raise notice 'Seed déjà appliqué : aucune action.';
    return;
  end if;

  v_today := (now() at time zone v_tz)::date;
  v_year  := to_char(v_today, 'YYYY');

  -- -------------------------------------------------------------------------
  -- Société et compte administrateur
  -- -------------------------------------------------------------------------
  insert into public.companies (id, name, siret, address, postal_code, city, timezone)
  values (c_company, 'TSF Mobilité Santé', '12345678900012',
          '12 rue de la Santé', '75014', 'Paris', v_tz);

  insert into public.company_activities (company_id, activity)
  values (c_company, 'taxi'), (c_company, 'ambulance'), (c_company, 'vsl');

  -- L'utilisateur Auth est créé sans mot de passe : voir l'en-tête du fichier.
  --
  -- L'insertion est construite dynamiquement parce que auth.users diffère selon
  -- l'environnement : le shim local n'a que le strict nécessaire, tandis que le
  -- vrai auth.users de Supabase porte des colonnes que GoTrue exige non nulles.
  -- On ne renseigne donc que les colonnes réellement présentes.
  -- created_at et updated_at sont explicites : le vrai auth.users ne leur donne
  -- aucun défaut, et GoTrue les lit dans un time.Time non optionnel. Laissés à
  -- NULL, toute connexion échoue par « unsupported Scan ... into *time.Time ».
  v_user_columns := 'id, email, email_confirmed_at, created_at, updated_at';
  v_user_values  := format('%L, %L, now(), now(), now()', c_admin, 'demo@tsf.fr');

  foreach v_column in array c_token_columns loop
    if exists (select 1 from information_schema.columns
               where table_schema = 'auth' and table_name = 'users'
                 and column_name = v_column) then
      v_user_columns := v_user_columns || ', ' || quote_ident(v_column);
      v_user_values  := v_user_values  || ', ' || quote_literal('');
    end if;
  end loop;

  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'aud') then
    v_user_columns := v_user_columns || ', aud, role';
    v_user_values  := v_user_values  || ', ''authenticated'', ''authenticated''';
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'instance_id') then
    v_user_columns := v_user_columns || ', instance_id';
    v_user_values  := v_user_values  || ', ''00000000-0000-0000-0000-000000000000''::uuid';
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users'
               and column_name = 'raw_app_meta_data') then
    v_user_columns := v_user_columns || ', raw_app_meta_data';
    v_user_values  := v_user_values
      || ', ''{"provider":"email","providers":["email"]}''::jsonb';
  end if;

  execute format(
    'insert into auth.users (%s) values (%s) on conflict (id) do nothing',
    v_user_columns, v_user_values
  );

  insert into public.profiles (id, company_id, username, first_name, last_name, phone, role)
  values (c_admin, c_company, 'demo', 'Camille', 'Martin', '06 12 34 56 78', 'admin');

  -- -------------------------------------------------------------------------
  -- Patients
  -- -------------------------------------------------------------------------
  insert into public.patients (id, company_id, first_name, last_name, phone, city, record_status)
  values
    ('30000000-0000-0000-0000-000000000001', c_company, 'Claire', 'Martin',  '06 11 22 33 44', 'Paris 15e',             'complet'),
    ('30000000-0000-0000-0000-000000000002', c_company, 'Jean',   'Dupont',  '06 22 33 44 55', 'Boulogne-Billancourt',  'a_verifier'),
    ('30000000-0000-0000-0000-000000000003', c_company, 'Sofia',  'Bernard', '06 33 44 55 66', 'Issy-les-Moulineaux',   'complet');

  v_patients := array[
    '30000000-0000-0000-0000-000000000001'::uuid,
    '30000000-0000-0000-0000-000000000002'::uuid,
    '30000000-0000-0000-0000-000000000003'::uuid
  ];

  insert into public.shared_transport_groups (id, company_id, label, scheduled_on)
  values (c_group, c_company, 'Groupe A', v_today);

  -- -------------------------------------------------------------------------
  -- Transports
  --   * 10 missions créées aujourd'hui, dont DEUX seront reposées sur le jour
  --     de référence de la facture B2 par le bloc suivant -> compteur
  --     « aujourd'hui » = 8
  --   * 1 mission annulée aujourd'hui         -> volontairement exclue, elle
  --     prouve que le compteur ignore les annulations
  --   * 3 missions les jours suivants          -> compteur « à venir » = 3
  --
  -- Pourquoi dix et non huit : les deux trajets de la facture 606b doivent
  -- tomber un jour NON MAJORÉ, faute de quoi le montant de référence change
  -- selon le jour où le seed s'applique — la convention taxi majore le samedi
  -- dès 12 heures, le dimanche et les jours fériés. Les remplacer ici garde le
  -- tableau de bord à 8 / 3 / 5 / 1 sans figer la démonstration.
  -- -------------------------------------------------------------------------
  for i in 0 .. 9 loop
    v_job := ('50000000-0000-0000-0000-' || lpad((i + 1)::text, 12, '0'))::uuid;
    insert into public.transport_jobs (
      id, company_id, patient_id, shared_group_id, transport_type, status,
      origin_address, destination_address, scheduled_at
    )
    values (
      v_job, c_company, v_patients[(i % 3) + 1],
      case when i in (5, 6) then c_group end,
      (array['taxi', 'ambulance', 'vsl'])[(i % 3) + 1]::public.activity_type,
      case when i < 5 then 'termine' else 'planifie' end::public.transport_status,
      (array['12 rue de la Santé, Paris', '5 avenue Victor Hugo, Boulogne',
             '18 rue Rouget de Lisle, Issy'])[(i % 3) + 1],
      (array['Hôpital Saint-Joseph', 'Clinique du Parc',
             'Centre médical Pasteur', 'Hôpital Cochin'])[(i % 4) + 1],
      ((v_today + (time '07:30' + (i * interval '75 minutes'))) at time zone v_tz)
    );
  end loop;

  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at
  )
  values (
    '50000000-0000-0000-0000-000000000099', c_company, v_patients[1], 'taxi', 'annule',
    '12 rue de la Santé, Paris', 'Hôpital Cochin',
    ((v_today + time '18:00') at time zone v_tz)
  );

  for i in 1 .. 3 loop
    insert into public.transport_jobs (
      id, company_id, patient_id, transport_type, status,
      origin_address, destination_address, scheduled_at
    )
    values (
      ('50000000-0000-0000-0000-' || lpad((100 + i)::text, 12, '0'))::uuid,
      c_company, v_patients[i], 'vsl', 'planifie',
      '12 rue de la Santé, Paris', 'Hôpital Saint-Joseph',
      ((v_today + i + time '09:00') at time zone v_tz)
    );
  end loop;

  -- -------------------------------------------------------------------------
  -- Prescriptions
  -- Les quatre états calculés sont représentés, afin que la rubrique
  -- Prescriptions ait du contenu réaliste et que le moteur soit exerçable.
  -- -------------------------------------------------------------------------
  insert into public.prescriptions
    (id, company_id, patient_id, transport_job_id, number, issued_on, valid_until, is_complete)
  values
    ('60000000-0000-0000-0000-000000000001', c_company, v_patients[1],
     '50000000-0000-0000-0000-000000000001', 'P-1048', v_today - 30, v_today + 200, true),
    ('60000000-0000-0000-0000-000000000002', c_company, v_patients[2],
     '50000000-0000-0000-0000-000000000002', 'P-1049', v_today - 60, v_today + 15,  true),
    ('60000000-0000-0000-0000-000000000003', c_company, v_patients[3],
     '50000000-0000-0000-0000-000000000003', 'P-1050', v_today - 400, v_today - 5,  true),
    ('60000000-0000-0000-0000-000000000004', c_company, v_patients[1],
     '50000000-0000-0000-0000-000000000004', 'P-1051', v_today - 10, null,          false),
    ('60000000-0000-0000-0000-000000000005', c_company, v_patients[2],
     '50000000-0000-0000-0000-000000000006', 'P-1052', v_today - 5,  v_today + 180, true);

  -- -------------------------------------------------------------------------
  -- Factures
  --   5 « à facturer » et 1 « rejetée » alimentent le tableau de bord.
  --   Les factures payées/envoyées existent pour donner des lots réalistes ;
  --   elles ne touchent aucun des quatre compteurs.
  --   Les 5 « à facturer » restent volontairement hors lot, afin que
  --   create_transmission_batch() ait de la matière éligible.
  -- -------------------------------------------------------------------------
  for i in 0 .. 4 loop
    insert into public.invoices (id, company_id, number, kind, status, title, amount_cents, issued_on)
    values (
      ('70000000-0000-0000-0000-' || lpad((90 + i)::text, 12, '0'))::uuid,
      c_company, 'F-' || v_year || '-' || lpad((90 + i)::text, 3, '0'),
      'transport', 'a_facturer', 'Transport sanitaire',
      7420 + i * 1260, v_today - i
    );
  end loop;

  insert into public.invoices (id, company_id, number, kind, status, title, amount_cents, issued_on)
  values ('70000000-0000-0000-0000-000000000086', c_company,
          'F-' || v_year || '-086', 'transport', 'rejetee', 'Transport sanitaire', 9680, v_today - 12);

  for i in 0 .. 2 loop
    insert into public.invoices (id, company_id, number, kind, status, title, amount_cents, issued_on)
    values (
      ('70000000-0000-0000-0000-' || lpad((80 + i)::text, 12, '0'))::uuid,
      c_company, 'F-' || v_year || '-' || lpad((80 + i)::text, 3, '0'),
      'transport', 'payee', 'Transport sanitaire', 8300 + i * 900, v_today - 40 + i
    );
  end loop;

  for i in 0 .. 1 loop
    insert into public.invoices (id, company_id, number, kind, status, title, amount_cents, issued_on)
    values (
      ('70000000-0000-0000-0000-' || lpad((83 + i)::text, 12, '0'))::uuid,
      c_company, 'F-' || v_year || '-' || lpad((83 + i)::text, 3, '0'),
      'transport', 'envoyee', 'Transport sanitaire', 7100 + i * 1500, v_today - 20 + i
    );
  end loop;

  insert into public.invoices (id, company_id, number, kind, status, title, amount_cents, issued_on)
  values
    ('70000000-0000-0000-0000-000000000017', c_company, 'FL-' || v_year || '-017',
     'libre', 'envoyee',   'Prestation complémentaire', 8200, v_today - 8),
    ('70000000-0000-0000-0000-000000000018', c_company, 'FL-' || v_year || '-018',
     'libre', 'brouillon', 'Assistance administrative', 6500, v_today - 3);

  -- -------------------------------------------------------------------------
  -- Lots de télétransmission et retours NOEMIE
  -- -------------------------------------------------------------------------
  insert into public.transmission_batches (id, company_id, number, status, prepared_at, sent_at)
  values
    (v_batch44, c_company, 'LOT-' || v_year || '-044', 'accepte', now() - interval '20 days', now() - interval '19 days'),
    (v_batch45, c_company, 'LOT-' || v_year || '-045', 'envoye',  now() - interval '4 days',  now() - interval '3 days');

  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  select v_batch44, i.id, c_company, 'accepte'
  from public.invoices i where i.company_id = c_company and i.status = 'payee';

  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  select v_batch45, i.id, c_company, 'envoye'
  from public.invoices i where i.company_id = c_company and i.status = 'envoyee' and i.kind = 'transport';

  insert into public.noemie_returns (id, company_id, number, status, batch_id, invoice_id, received_on, label)
  values
    ('90000000-0000-0000-0000-000000002481', c_company, 'N-2481', 'accepte',
     v_batch44, null, v_today - 18, 'Lot ' || v_year || '-044'),
    ('90000000-0000-0000-0000-000000002480', c_company, 'N-2480', 'rejet_a_traiter',
     null, '70000000-0000-0000-0000-000000000086', v_today - 10, 'Facture F-' || v_year || '-086');

  raise notice 'Seed TSF appliqué : société % / compte demo@tsf.fr (sans mot de passe).', c_company;
end
$seed$;

-- =============================================================================
-- Référentiel tarifaire conventionnel.
--
-- Chaque ligne porte sa source, et les sources ne se valent pas :
--
--   * `c_conv` — relevé dans l'annexe 2 de la convention-cadre du 29/07/2025.
--     Valeur opposable, celle que le CNDA contrôle à l'examen de conformité.
--   * `c_memo` — mémento du cahier de test CNDA. Opposable pour la recette :
--     seuils de trajet seul et suppléments forfaitaires des caisses 261 / 381 /
--     691 y sont donnés en toutes lettres.
--   * `c_a30`  — illustration de l'Annexe 30, à confronter à la convention.
--   * `c_demo` — valeur de démonstration TSF, sans portée conventionnelle.
--
-- DATE D'EFFET : 01/07/2025, ET NON 01/11/2025
--
-- La convention est entrée en vigueur le 01/11/2025. Mais TOUS les cas du
-- cahier de test sont datés de juillet 2025, et les consignes imposent d'y
-- appliquer les tarifs de cette même convention. Un barème daté du 01/11/2025
-- ne couvre aucun de ces trajets : `app.tariff_parameter()` filtre sur
-- `effective_from <= p_on` et ne renvoie RIEN au 01/07/2025, si bien que le
-- moteur retombe silencieusement sur les valeurs de repli écrites dans ses
-- `coalesce`. Le référentiel serait juste et inutilisé.
--
-- Cette base est une base de RECETTE : le cahier de test y fait autorité. Une
-- base de production doit porter la date réelle du 01/11/2025, et modéliser la
-- convention antérieure pour les périodes qui la précèdent.
--
-- Ce bloc n'appartient à aucune société : le référentiel est partagé, et c'est
-- précisément ce que le § 9.1 du cahier des charges consolidé exige.
-- =============================================================================

do $tariffs$
declare
  c_from constant date := date '2025-07-01';
  c_conv constant text := 'Convention-cadre du 29/07/2025, annexe 2 (JORFTEXT000052060568)';
  c_a30  constant text := 'Annexe 30 V2 du 26/09/2025 — valeurs d''exemple';
  c_memo constant text := 'Mémento du cahier de test CNDA v03.00.00';
  c_demo constant text := 'Valeur de démonstration TSF, sans portée conventionnelle';
begin
  if exists (select 1 from public.tariff_parameters where scope = 'national') then
    raise notice 'Référentiel tarifaire déjà présent : aucune modification.';
    return;
  end if;

  -- --- National ------------------------------------------------------------
  insert into public.tariff_parameters (scope, scope_value, parameter_key, value_cents, value_numeric, source, effective_from)
  values
    ('national', '', 'forfait_fx1',                   1300, null, c_a30, c_from),
    ('national', '', 'forfait_fx2',                   2800, null, c_a30, c_from),
    ('national', '', 'tarif_tpmr',                    3000, null, c_a30, c_from),
    ('national', '', 'forfait_distance_min_km',       null,    4, c_a30, c_from),
    ('national', '', 'vide_seuil_km',                 null,   50, c_a30, c_from),
    ('national', '', 'vide_coefficient_avant_seuil',  null, 0.25, c_a30, c_from),
    ('national', '', 'vide_coefficient_apres_seuil',  null, 0.50, c_a30, c_from),
    ('national', '', 'majoration_nuit',               null, 0.50, c_a30, c_from),
    ('national', '', 'majoration_ferie',              null, 0.50, c_a30, c_from),
    ('national', '', 'abattement_2_patients',         null, 0.23, c_a30, c_from),
    ('national', '', 'abattement_3_patients',         null, 0.35, c_a30, c_from),
    ('national', '', 'abattement_4_patients',         null, 0.37, c_a30, c_from),
    ('national', '', 'abattement_trajet_seul',        null, 0.05, c_a30, c_from),
    -- Le seuil national est un minimum ; chaque caisse peut l'élever, et le
    -- formulaire le dit en note de bas de page.
    ('national', '', 'seuil_trajet_seul_km',          null,   30, c_a30, c_from),
    -- Bornes de la plage de nuit. Paramétrées et non écrites en dur : le cas
    -- de recette C17 éprouve précisément les frontières autour de 20 h et 8 h.
    ('national', '', 'nuit_heure_debut',              null,   20, c_a30, c_from),
    ('national', '', 'nuit_heure_fin',                null,    8, c_a30, c_from),
    -- « samedi à compter de 12 heures (heure de prise en charge du patient) ».
    -- Paramétrée et non écrite en dur, comme les bornes de la nuit : le § 2.7
    -- du cahier de test exige que cette donnée nationale soit affichable,
    -- historisée et non modifiable depuis la facturation.
    ('national', '', 'majoration_samedi_heure_debut',  null,   12, c_conv, c_from);

  -- --- Tarif kilométrique, par département d'ADS ---------------------------
  insert into public.tariff_parameters (scope, scope_value, parameter_key, value_cents, source, effective_from)
  values
    -- Les deux départements que le cahier de test met en jeu, relevés dans
    -- l'annexe 2. Ce sont eux qui décident du montant kilométrique de vingt et
    -- un cas sur vingt-sept : le mémento ne donne PAS le tarif km, il renvoie à
    -- « la dernière Convention ».
    ('departement', '38', 'tarif_km', 122, c_conv, c_from),   -- Isère
    ('departement', '26', 'tarif_km', 116, c_conv, c_from),   -- Drôme
    -- Non relevés dans l'annexe 2 : aucun cas de test n'en dépend, et une
    -- valeur devinée vaudrait moins que l'aveu qu'elle n'est pas vérifiée.
    -- Le Rhône est à 1,07 €, qui se trouve être le plancher national.
    ('departement', '42', 'tarif_km', 108, c_a30,  c_from),
    ('departement', '69', 'tarif_km', 107, c_a30,  c_from),
    ('departement', '75', 'tarif_km', 110, c_demo, c_from);

  -- --- Seuil de trajet seul et suppléments, par caisse de l'ADS ------------
  -- Le mémento CNDA donne 30 km pour la caisse 261, 33 pour la 381 et 35 pour
  -- la 691 : la valeur locale l'emporte sur le minimum national.
  insert into public.tariff_parameters (scope, scope_value, parameter_key, value_numeric, source, effective_from)
  values
    ('organisme', '261', 'seuil_trajet_seul_km', 30, c_memo, c_from),
    ('organisme', '381', 'seuil_trajet_seul_km', 33, c_memo, c_from),
    ('organisme', '691', 'seuil_trajet_seul_km', 35, c_memo, c_from),
    ('organisme', '751', 'seuil_trajet_seul_km', 30, c_demo, c_from);

  insert into public.tariff_parameters (scope, scope_value, parameter_key, value_cents, source, effective_from)
  values
    ('organisme', '261', 'supplement_forfaitaire_01',  581, c_memo, c_from),
    ('organisme', '261', 'supplement_forfaitaire_02',  781, c_memo, c_from),
    ('organisme', '261', 'supplement_forfaitaire_03',  981, c_memo, c_from),
    ('organisme', '381', 'supplement_forfaitaire_01',  711, c_memo, c_from),
    ('organisme', '381', 'supplement_forfaitaire_02',  911, c_memo, c_from),
    ('organisme', '381', 'supplement_forfaitaire_03', 1111, c_memo, c_from),
    ('organisme', '691', 'supplement_forfaitaire_01', 1211, c_memo, c_from),
    ('organisme', '691', 'supplement_forfaitaire_02', 1411, c_memo, c_from),
    ('organisme', '691', 'supplement_forfaitaire_03', 1611, c_memo, c_from),
    ('organisme', '751', 'supplement_forfaitaire_01',  420, c_demo, c_from),
    ('organisme', '751', 'supplement_forfaitaire_02',  620, c_demo, c_from),
    ('organisme', '751', 'supplement_forfaitaire_03',  820, c_demo, c_from);

  raise notice 'Référentiel tarifaire appliqué (valeurs d''exemple, effet au %).', c_from;
end
$tariffs$;

-- =============================================================================
-- Jeu de démonstration B2 — formulaire 606b-09/2025.
--
-- Bloc SÉPARÉ du seed principal, avec sa propre garde d'idempotence : il doit
-- pouvoir s'appliquer sur une base où le seed d'origine a déjà tourné.
--
-- Il ne change AUCUN des compteurs documentés (8/3/5/1) : il n'ajoute ni
-- transport ni facture, il enrichit ce qui existe. Les lignes de tarification
-- posées sur F-…-090 totalisent exactement son montant actuel, 7 420 centimes,
-- pour que les agrégats des tests restent vrais.
--
-- Les NIR ci-dessous portent un mois de naissance « 99 », qui n'existe pas.
-- Ils sont donc structurellement valides tout en étant impossibles à confondre
-- avec le numéro d'une personne réelle. Leur clé de contrôle est CALCULÉE et non
-- recopiée : une clé écrite à la main serait fausse et le seed échouerait à la
-- première application. Aucune donnée de la vidéo n'est reprise ici.
-- =============================================================================

do $b2$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';

  c_driver1 constant uuid := 'a0000000-0000-0000-0000-000000000001';
  c_driver2 constant uuid := 'a0000000-0000-0000-0000-000000000002';
  c_car1    constant uuid := 'a1000000-0000-0000-0000-000000000001';
  c_car2    constant uuid := 'a1000000-0000-0000-0000-000000000002';
  c_presc   constant uuid := 'a2000000-0000-0000-0000-000000000001';
  c_insured constant uuid := 'a3000000-0000-0000-0000-000000000001';

  -- Jean Dupont et ses deux trajets du jour : l'aller et le retour de la
  -- facture F-…-090, la seule que ce bloc rend complète.
  c_patient constant uuid := '30000000-0000-0000-0000-000000000002';
  c_sofia   constant uuid := '30000000-0000-0000-0000-000000000003';
  c_leg1    constant uuid := '50000000-0000-0000-0000-000000000002';
  c_leg2    constant uuid := '50000000-0000-0000-0000-000000000005';
  c_prescr  constant uuid := '60000000-0000-0000-0000-000000000002';
  c_invoice constant uuid := '70000000-0000-0000-0000-000000000090';

  -- Corps du NIR, sans la clé : elle est calculée à l'insertion.
  c_nir_insured constant text := '1999999000000';
  c_nir_patient constant text := '2999999000000';

  v_year_start date;
  v_ref_day    date;
begin
  if exists (select 1 from public.drivers where id = c_driver1) then
    raise notice 'Jeu de démonstration B2 déjà présent : aucune modification.';
    return;
  end if;
  if not exists (select 1 from public.companies where id = c_company) then
    raise notice 'Société de démonstration absente : bloc B2 ignoré.';
    return;
  end if;

  v_year_start := date_trunc('year', (now() at time zone 'Europe/Paris'))::date;

  -- --- Données fixes de l'entreprise de taxi -------------------------------
  update public.companies
     set am_number      = '751234567',
         signature_city = 'Paris',
         -- Acheminement et affiliation du mémento CNDA : régime 01, caisse 348,
         -- centre 9881, destinataire unique des flux de test.
         b2_settings    = jsonb_build_object(
                            'mode', 'b2', 'test_only', true,
                            'destinataire', '01348',
                            'regime', '01', 'caisse', '348', 'centre', '9881'),
         -- Numéro générique des tests à distance, publié par le CNDA dans son
         -- volet technique. `b2_test_mode` reste vrai : ce numéro ne doit
         -- JAMAIS partir en production.
         b2_agreement_number = 'TESTCNDA0100',
         b2_test_mode        = true
   where id = c_company;

  -- --- Référentiels --------------------------------------------------------
  insert into public.drivers (id, company_id, first_name, last_name, licence_number)
  values (c_driver1, c_company, 'Marc',  'Leroy',  'PC-75-114523'),
         (c_driver2, c_company, 'Nadia', 'Amrani', 'PC-75-118874');

  -- L'ADS porte sa commune, son département et sa caisse : c'est de là que le
  -- barème tire le tarif kilométrique, le seuil de trajet seul et les
  -- suppléments forfaitaires.
  insert into public.vehicles (id, company_id, registration, ads_number, is_tpmr,
                               ads_insee, ads_department, ads_local_organisme)
  values (c_car1, c_company, 'AB-123-CD', '7500412', false, '75056', '75', '751'),
         (c_car2, c_company, 'EF-456-GH', '7500887', true,  '75056', '75', '751');

  insert into public.prescribers (
    id, company_id, first_name, last_name, am_number, rpps,
    structure_name, structure_identifier, structure_identifier_kind
  )
  values (c_presc, c_company, 'Hélène', 'Roussel', '751122334', '10101010101',
          'Centre de santé Bastille', '750000123', 'finess');

  -- Assuré distinct du bénéficiaire : le cas que la zone « Assuré(e) » du
  -- formulaire existe pour couvrir.
  insert into public.insureds (id, company_id, first_name, last_name, birth_name, nir, birth_date)
  values (c_insured, c_company, 'Paul', 'Bernard', '',
          c_nir_insured || lpad(app.nir_control_key(c_nir_insured)::text, 2, '0'),
          date '1970-04-11');

  update public.patients
     set insured_id = c_insured
   where id = c_sofia;

  -- --- Barème conventionnel, en vigueur depuis le 1er janvier --------------
  insert into public.company_tariffs (company_id, code, label, amount_cents, effective_from)
  values (c_company, 'fx',  'Forfait de prise en charge', 2400, v_year_start),
         (c_company, 'kxn', 'Tarif kilométrique',          120, v_year_start),
         (c_company, 'sx1', 'Supplément local',            420, v_year_start),
         (c_company, 'pea', 'Péage',                       800, v_year_start),
         (c_company, 'tmr', 'Transport de personne à mobilité réduite', 200, v_year_start);

  -- --- Bénéficiaire complet ------------------------------------------------
  update public.patients
     set nir            = c_nir_patient || lpad(app.nir_control_key(c_nir_patient)::text, 2, '0'),
         birth_date     = date '1958-02-23',
         birth_rank     = 1,
         address        = '18 rue des Lilas',
         postal_code    = '92100',
         payment_center = 'CPAM de Paris',
         mutual_section = 'Section 01',
         record_status  = 'complet'
   where id = c_patient;

  -- --- Les deux trajets, aller et retour -----------------------------------
  --
  -- Ils sont reposés sur le JOUR ORDINAIRE le plus récent — ni dimanche, ni
  -- férié. Laissés sur le jour courant, ils portaient une majoration un jour
  -- sur sept, et le montant de référence de 86,68 € cessait d'être vrai sans
  -- que rien dans le code ne change.
  -- Recule jusqu'au dernier jour NON MAJORÉ, et STRICTEMENT ANTÉRIEUR À
  -- AUJOURD'HUI.
  --
  -- Deux exigences se superposent ici, et il faut les deux.
  --
  --   1. Le jour ne doit pas être majoré. La convention majore de 50 % « samedi
  --      à compter de 12 heures (heure de prise en charge du patient) et
  --      dimanche », ainsi que les jours fériés — et l'un des deux trajets de la
  --      facture est pris en charge à 12 h 30. Sans cela, le montant de
  --      référence de F-…-090 change selon le jour où le seed s'applique.
  --
  --   2. Le jour doit être PASSÉ. Ces deux trajets sont deux des dix créés
  --      « aujourd'hui » ; les reposer ailleurs est ce qui ramène le compteur du
  --      tableau de bord de 10 à 8. La boucle partait d'aujourd'hui : elle ne
  --      reculait donc que le dimanche et les jours fériés, et le compteur
  --      valait 10 le reste de la semaine. Le test 05 ne passait qu'un jour sur
  --      sept, pour une raison étrangère à ce qu'il éprouve.
  v_ref_day := (now() at time zone 'Europe/Paris')::date - 1;
  while extract(dow from v_ref_day) in (0, 6) or app.is_french_holiday(v_ref_day, '75') loop
    v_ref_day := v_ref_day - 1;
  end loop;

  update public.transport_jobs j
     set scheduled_at = ((v_ref_day + (j.scheduled_at at time zone 'Europe/Paris')::time)
                          at time zone 'Europe/Paris')
   where j.id in (c_leg1, c_leg2);

  update public.transport_jobs
     set direction          = 'aller',
         departure_at       = scheduled_at,
         arrival_at         = scheduled_at + interval '35 minutes',
         origin_insee       = '75056',
         destination_insee  = '75056',
         destination_finess = '750000123',
         distance_km        = 12.4,
         driver_id          = c_driver1,
         vehicle_id         = c_car1,
         km_rate_cents      = 120,
         -- Supplément forfaitaire n° 01 et péage : le trajet aller exerce deux
         -- compartiments de plus, pour que la grille de tarification du 606b
         -- soit démontrée en entier plutôt qu'à moitié.
         local_supplement_code = '01',
         toll_cents         = 800
   where id = c_leg1;

  update public.transport_jobs
     set direction          = 'retour',
         departure_at       = scheduled_at,
         arrival_at         = scheduled_at + interval '40 minutes',
         origin_insee       = '75056',
         destination_insee  = '75056',
         origin_finess      = '750000123',
         distance_km        = 12.4,
         driver_id          = c_driver1,
         -- Véhicule TPMR au retour : le cinquième compartiment est exercé.
         vehicle_id         = c_car2,
         is_tpmr            = true,
         km_rate_cents      = 120,
         toll_cents         = 0
   where id = c_leg2;

  -- --- Référentiels de caisse et de mutuelle -------------------------------
  --
  -- Les codes sont ceux du mémento CNDA — régime 01, caisse 348, centre 9881.
  -- Portés par un référentiel plutôt que par un libellé, ils acheminent le
  -- type 2 et permettront de scinder les lots par organisme débiteur.
  insert into public.health_funds (
    id, company_id, name, grand_regime, caisse, centre, department)
  values ('b0000000-0000-0000-0000-000000000001', c_company,
          'CPAM de Paris', '01', '348', '9881', '75')
  on conflict (id) do nothing;

  insert into public.mutuals (id, company_id, name, contract_type, oc_number)
  values ('b1000000-0000-0000-0000-000000000001', c_company,
          'Mutuelle Générale', '07', 'OC0000001')
  on conflict (id) do nothing;

  -- --- Prescription complète -----------------------------------------------
  update public.prescriptions
     set prescriber_id  = c_presc,
         online_number  = 'PEL-2026-004471',
         health_fund_id = 'b0000000-0000-0000-0000-000000000001',
         mutual_id      = 'b1000000-0000-0000-0000-000000000001',
         -- Les libellés restent : les factures déjà validées les portent dans
         -- leur instantané. Ce sont désormais des copies d'affichage.
         fund           = 'CPAM de Paris',
         mutual         = 'Mutuelle Générale',
         exemption_code = '4',
         coverage_rate  = 65
   where id = c_prescr;

  -- --- Facture F-…-090 : deux trajets, cinq lignes, 7 420 centimes ---------
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_invoice, c_leg1, c_company, 1, 'a_facturer'),
         (c_invoice, c_leg2, c_company, 2, 'a_facturer');

  update public.invoices
     set transport_job_id       = c_leg1,
         forfait_kind           = 'fx1',
         coverage_rate          = 65,
         advance_waiver         = 'totale',
         direct_payment         = true,
         signature_impossible   = true,
         signed_city            = 'Paris'
   where id = c_invoice;

  -- Les deux références de retour NOEMIE : 531 pour un paiement, 900 pour un
  -- rejet ou un signalement. Les confondre empêche de router le traitement.
  update public.noemie_returns set reference = '531' where status = 'accepte'   and company_id = c_company;
  update public.noemie_returns set reference = '900' where status <> 'accepte'  and company_id = c_company;

  -- Les lignes ne sont PAS saisies : elles sortent du barème. C'est ce que le
  -- § 9.2 du cahier des charges consolidé exige — les montants calculés ne sont
  -- pas forçables — et cela rend le jeu de démonstration cohérent avec le
  -- moteur plutôt qu'avec des chiffres écrits à la main.
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_invoice, c_company, c.code,
         c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_invoice) c;

  raise notice 'Jeu de démonstration B2 appliqué : F-…-090 est complète et prête à valider.';
end
$b2$;

-- =============================================================================
-- Signatures et attestations de démonstration.
--
-- Bloc séparé, avec sa propre garde : il doit s'appliquer sur une base où les
-- blocs précédents ont déjà tourné.
--
-- Les empreintes ci-dessous sont des VALEURS DE REMPLISSAGE déterministes, pas
-- des tracés réels : aucun fichier ne leur correspond dans le stockage. Elles
-- suffisent à éprouver la chaîne — figement, contrôle de complétude, présence
-- dans l'instantané — sans embarquer d'image de signature dans le dépôt.
-- =============================================================================

do $b2sign$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_leg1    constant uuid := '50000000-0000-0000-0000-000000000002';
  c_leg2    constant uuid := '50000000-0000-0000-0000-000000000005';
  c_invoice constant uuid := '70000000-0000-0000-0000-000000000090';

  v_today   date;
  v_carrier uuid;
begin
  if exists (select 1 from public.signature_assets where company_id = c_company) then
    raise notice 'Signatures de démonstration déjà présentes : aucune modification.';
    return;
  end if;
  if not exists (select 1 from public.transport_jobs where id = c_leg1) then
    raise notice 'Transports de démonstration absents : bloc signatures ignoré.';
    return;
  end if;

  v_today := (now() at time zone 'Europe/Paris')::date;

  insert into public.signature_assets (company_id, kind, storage_path, sha256, byte_size)
  values (c_company, 'signature_transporteur',
          c_company::text || '/signatures/signature_transporteur/demo.png',
          md5('tsf-demo-carrier') || md5('tsf-demo-carrier-suite'), 2048)
  returning id into v_carrier;

  -- L'attestation est recueillie à la fin de chaque course, pas au moment de
  -- facturer. Le patient de démonstration ne peut pas signer : la case
  -- « impossibilité de signer » remplace le tracé.
  insert into public.transport_attestations (
    transport_job_id, company_id, place, attested_on,
    signature_impossible, shared_transport_refused
  )
  values (c_leg1, c_company, 'Paris', v_today, true, false),
         (c_leg2, c_company, 'Paris', v_today, true, false);

  -- Signature du transporteur : manuelle, propre à CETTE facture. Elle n'est
  -- jamais déduite du cachet permanent de la société.
  update public.invoices
     set company_signature_asset_id = v_carrier,
         company_signed_at          = now(),
         attestation_city           = 'Paris',
         attestation_on             = v_today,
         invoice_copy               = 'organisme'
   where id = c_invoice;

  raise notice 'Signatures et attestations de démonstration appliquées.';
end
$b2sign$;

-- =============================================================================
-- Facture réservée aux tests d'intégration iOS.
--
-- POURQUOI UNE FACTURE À PART
--
-- La chaîne complète — valider, mettre en lot, produire le fichier — FIGE la
-- facture, et le figement est irréversible par conception. Un test qui la
-- consommerait sur `F-…-090` empêcherait ensuite les tests SQL d'éprouver le
-- refus de valider une facture incomplète. Cette facture-ci est donc dédiée.
--
-- Elle ne perturbe aucun compteur : ses transports sont datés d'il y a trente
-- jours, donc absents de « aujourd'hui » et de « à venir », et son statut est
-- « brouillon », donc absent de « à facturer ». Son numéro sort du format
-- `F-AAAA-NNN`, si bien que la numérotation automatique l'ignore.
-- =============================================================================

do $b2it$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_patient constant uuid := '30000000-0000-0000-0000-000000000002';
  c_driver  constant uuid := 'a0000000-0000-0000-0000-000000000001';
  c_car1    constant uuid := 'a1000000-0000-0000-0000-000000000001';
  c_car2    constant uuid := 'a1000000-0000-0000-0000-000000000002';
  c_presc   constant uuid := 'a2000000-0000-0000-0000-000000000001';

  c_legA    constant uuid := '5a000000-0000-0000-0000-000000000001';
  c_legB    constant uuid := '5a000000-0000-0000-0000-000000000002';
  c_pres    constant uuid := '6a000000-0000-0000-0000-000000000001';
  c_invoice constant uuid := '7a000000-0000-0000-0000-000000000001';

  v_day     timestamptz;
  v_carrier uuid;
begin
  if exists (select 1 from public.invoices where id = c_invoice) then
    raise notice 'Facture d''intégration déjà présente : aucune modification.';
    return;
  end if;
  if not exists (select 1 from public.drivers where id = c_driver) then
    raise notice 'Référentiels absents : facture d''intégration ignorée.';
    return;
  end if;

  v_day := (((now() at time zone 'Europe/Paris')::date - 30) + time '10:00')
           at time zone 'Europe/Paris';

  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at,
    direction, departure_at, arrival_at, origin_insee, destination_insee,
    distance_km, driver_id, vehicle_id, km_rate_cents,
    local_supplement_code, toll_cents, is_tpmr, passenger_count
  )
  values
    (c_legA, c_company, c_patient, 'taxi', 'termine',
     '18 rue des Lilas, Boulogne-Billancourt', 'Hôpital Ambroise-Paré', v_day,
     'aller', v_day, v_day + interval '35 minutes', '75056', '75056',
     12.4, c_driver, c_car1, 120, '01', 800, false, 1),
    (c_legB, c_company, c_patient, 'taxi', 'termine',
     'Hôpital Ambroise-Paré', '18 rue des Lilas, Boulogne-Billancourt',
     v_day + interval '4 hours',
     'retour', v_day + interval '4 hours', v_day + interval '4 hours 40 minutes',
     '75056', '75056', 12.4, c_driver, c_car2, 120, null, 0, true, 1);

  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on, valid_until,
    is_complete, prescriber_id, fund, coverage_rate
  )
  values (c_pres, c_company, c_patient, c_legA, 'P-IT-0001',
          (now() at time zone 'Europe/Paris')::date - 40,
          (now() at time zone 'Europe/Paris')::date + 300,
          true, c_presc, 'CPAM de Paris', 65);

  insert into public.transport_attestations (
    transport_job_id, company_id, place, attested_on,
    signature_impossible, shared_transport_refused
  )
  values (c_legA, c_company, 'Paris', (now() at time zone 'Europe/Paris')::date - 30, true, false),
         (c_legB, c_company, 'Paris', (now() at time zone 'Europe/Paris')::date - 30, true, false);

  select id into v_carrier from public.signature_assets
   where company_id = c_company and kind = 'signature_transporteur' limit 1;

  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    transport_job_id, issued_on, forfait_kind, coverage_rate,
    advance_waiver, direct_payment, signature_impossible,
    signed_city, signed_on, attestation_city, attestation_on,
    company_signature_asset_id, company_signed_at, invoice_copy
  )
  values (c_invoice, c_company, 'F-IT-2026-001', 'transport', 'brouillon',
          'Transport sanitaire — intégration', 0, c_legA,
          (now() at time zone 'Europe/Paris')::date - 30, 'fx1', 65,
          'totale', true, true,
          'Paris', (now() at time zone 'Europe/Paris')::date - 30,
          'Paris', (now() at time zone 'Europe/Paris')::date - 30,
          v_carrier, now(), 'organisme');

  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_invoice, c_legA, c_company, 1, 'brouillon'),
         (c_invoice, c_legB, c_company, 2, 'brouillon');

  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_invoice, c_company, c.code,
         c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_invoice) c;

  raise notice 'Facture d''intégration F-IT-2026-001 prête (brouillon, hors compteurs).';
end
$b2it$;

-- =============================================================================
-- Société de recette CNDA — mémento du cahier de test v03.00.00.
--
-- POURQUOI UNE SECONDE SOCIÉTÉ
--
-- La conformité se passe avec le numéro de facturation 992521013, la société
-- TAXIS CNDA de Grenoble, six véhicules et leurs ADS, un prescripteur unique.
-- Rien de tout cela ne ressemble à la démonstration parisienne, dont les
-- compteurs 8 / 3 / 5 / 1 sont asservis par les tests. Écraser la démonstration
-- casserait ces tests ; faire cohabiter les deux sociétés ne casse rien, et la
-- RLS garantit qu'elles ne se voient pas.
--
-- CE QUE CE BLOC NE POSE PAS, ET POURQUOI
--
-- Ni transport, ni prescription, ni facture. Les consignes du cahier de test
-- l'interdisent pour la phase de conformité : « les factures doivent être
-- saisies, et non préparées à l'avance (hormis, éventuellement, les fiches
-- patients / prescripteurs) ». Ce bloc pose donc exactement ce que le CNDA
-- autorise à pré-charger, et pas une ligne de plus.
--
-- Les trois NIR sont ceux du cahier, recopiés tels quels. Leur clé de contrôle
-- est vérifiée par app.guard_nir() : les trois passent le modulo 97, ce qui
-- confirme au passage que la lecture du PDF est exacte.
-- =============================================================================

do $cnda$
declare
  -- Espace de noms propre à la recette CNDA. Les préfixes 1x/2x sont déjà pris
  -- par la démonstration ET par les fixtures de test — `21000000-…-0001` y
  -- désigne l'administrateur de la société B, dont la collision faisait échouer
  -- toute la suite.
  c_company constant uuid := 'c0000000-0000-0000-0000-000000000001';
  c_admin   constant uuid := 'c1000000-0000-0000-0000-000000000001';
  c_driver  constant uuid := 'b0000000-0000-0000-0000-000000000001';
  c_presc   constant uuid := 'b2000000-0000-0000-0000-000000000001';
  c_fund    constant uuid := 'b4000000-0000-0000-0000-000000000001';
  c_mutual  constant uuid := 'b5000000-0000-0000-0000-000000000001';

  -- AUCUN SIRET N'EST FOURNI PAR LE CNDA pour la société de taxi : seul celui
  -- de la STRUCTURE DU PRESCRIPTEUR l'est (77777777201212, plan de tests Rev6),
  -- et il reste au prescripteur. Le schéma impose pourtant un SIRET de 14
  -- chiffres à toute société : la colonne porte donc un code TECHNIQUE, des
  -- zéros, qui ne peut passer ni pour un établissement réel ni pour une valeur
  -- du CNDA. L'ancienne valeur, 99252101300000, ressemblait à un SIRET tiré du
  -- numéro de facturation 992521013 : c'était une invention.
  --
  -- Il ne sort nulle part : ni dans le B2 (type 1 raison sociale, type 6
  -- agrément), ni sur la facture papier, dont « entreprise_identifiant » porte
  -- le numéro AM. Le retirer tout à fait demanderait de rendre la colonne
  -- facultative, par une migration.
  c_siret   constant text := '00000000000000';

  v_tz      constant text := 'Europe/Paris';

  -- Mêmes colonnes de jetons GoTrue que le seed principal : auth.users diffère
  -- selon qu'on tourne sur le shim local ou sur un vrai Supabase.
  c_token_columns constant text[] := array[
    'confirmation_token', 'recovery_token', 'email_change',
    'email_change_token_new', 'email_change_token_current',
    'phone_change', 'phone_change_token', 'reauthentication_token'
  ];
  v_user_columns text;
  v_user_values  text;
  v_column       text;
begin
  if exists (select 1 from public.companies where id = c_company) then
    raise notice 'Société de recette CNDA déjà présente : aucune modification.';
    return;
  end if;

  -- -------------------------------------------------------------------------
  -- Société de taxi
  --
  -- Spécialité 56 et caisse de rattachement 381 viennent du mémento. Elles
  -- vivent dans b2_settings faute de colonne dédiée : ce sont des données
  -- d'acheminement B2, du même ordre que le régime et le centre déjà rangés là.
  -- -------------------------------------------------------------------------
  insert into public.companies (
    id, name, siret, address, postal_code, city, timezone,
    am_number, signature_city, b2_settings,
    b2_agreement_number, b2_test_mode,
    b2_emitter_type, b2_emitter_number, b2_recipient_type,
    b2_centre_informatique, b2_software_name, b2_publisher_name
  )
  values (
    c_company, 'TAXIS CNDA', c_siret,
    '3 place de la Gare', '38000', 'Grenoble', v_tz,
    -- Numéro de facturation attribué par le CNDA, plan de tests révision 6.
    '992521013', 'Grenoble',
    jsonb_build_object(
      'mode', 'b2', 'test_only', true,
      -- Destinataire unique des flux de test, volet technique § 1.2.3.
      'destinataire', '01348',
      'regime', '01', 'caisse', '348', 'centre', '9881',
      'specialite_ps', '56', 'caisse_rattachement', '381'
    ),
    -- Numéro générique des tests à distance. b2_test_mode reste vrai : le
    -- générateur refuse ce numéro dès qu'on prétend sortir du mode test.
    'TESTCNDA0100', true,
    'TP', '992521013', 'CP',
    -- « Dans le cadre des tests CNDA, le centre informatique doit être
    -- valorisé "000" » — consignes du cahier de test.
    '000',
    -- Nom du logiciel ET numéro de version complet, zone de message du
    -- type 000 positions 92-128. Volet technique § 1.2.4.
    'TSF 1.0',
    -- VALID-PTV-001 § 6.4 fait porter à cette même zone le nom de l'éditeur :
    -- c'est par elle que le service Validation reconnaît nos flux parmi ceux de
    -- tous les éditeurs en campagne. Les deux exigences tiennent ensemble dans
    -- les trente-sept caractères disponibles.
    'HK INVEST'
  );

  insert into public.company_activities (company_id, activity)
  values (c_company, 'taxi');

  -- -------------------------------------------------------------------------
  -- Compte de connexion, créé SANS mot de passe.
  -- Le secret est posé par supabase/local/10_demo_password.sql, jamais ici.
  -- -------------------------------------------------------------------------
  v_user_columns := 'id, email, email_confirmed_at, created_at, updated_at';
  v_user_values  := format('%L, %L, now(), now(), now()', c_admin, 'cnda@tsf.fr');

  foreach v_column in array c_token_columns loop
    if exists (select 1 from information_schema.columns
               where table_schema = 'auth' and table_name = 'users'
                 and column_name = v_column) then
      v_user_columns := v_user_columns || ', ' || quote_ident(v_column);
      v_user_values  := v_user_values  || ', ' || quote_literal('');
    end if;
  end loop;

  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'aud') then
    v_user_columns := v_user_columns || ', aud, role';
    v_user_values  := v_user_values  || ', ''authenticated'', ''authenticated''';
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'instance_id') then
    v_user_columns := v_user_columns || ', instance_id';
    v_user_values  := v_user_values  || ', ''00000000-0000-0000-0000-000000000000''::uuid';
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users'
               and column_name = 'raw_app_meta_data') then
    v_user_columns := v_user_columns || ', raw_app_meta_data';
    v_user_values  := v_user_values
      || ', ''{"provider":"email","providers":["email"]}''::jsonb';
  end if;

  execute format(
    'insert into auth.users (%s) values (%s) on conflict (id) do nothing',
    v_user_columns, v_user_values
  );

  insert into public.profiles (id, company_id, username, first_name, last_name, role)
  values (c_admin, c_company, 'cnda', 'Souleimane', 'Habbani', 'admin');

  -- -------------------------------------------------------------------------
  -- Conducteur — le mémento n'en connaît qu'un, cité sur tous les trajets.
  -- -------------------------------------------------------------------------
  insert into public.drivers (id, company_id, first_name, last_name)
  values (c_driver, c_company, 'Jean', 'MARTIN');

  -- -------------------------------------------------------------------------
  -- Véhicules et autorisations de stationnement.
  --
  -- C'est de l'ADS que le moteur tire le tarif kilométrique (par département),
  -- le seuil de trajet seul et les suppléments forfaitaires (par caisse). Une
  -- erreur ici se propage à tous les montants du cas.
  --
  -- `is_tpmr` : le mémento ne dit pas quels véhicules sont équipés, mais les
  -- cas de test réclament le supplément TPMR sur AD-001-EF (cas 11, 14, 18, 19)
  -- et AD-002-FG (cas 07 à 15). Les deux sont donc marqués équipés ; les autres
  -- ne portent aucun trajet TPMR dans le cahier.
  -- -------------------------------------------------------------------------
  insert into public.vehicles (
    id, company_id, registration, ads_number, is_tpmr,
    ads_insee, ads_department, ads_local_organisme
  )
  values
    ('b1000000-0000-0000-0000-000000000001', c_company, 'AD-001-EF', '381851', true,  '38185', '38', '381'),
    ('b1000000-0000-0000-0000-000000000002', c_company, 'AD-002-FG', '380531', true,  '38053', '38', '381'),
    ('b1000000-0000-0000-0000-000000000003', c_company, 'AD-003-GH', '385092', false, '38509', '38', '381'),
    ('b1000000-0000-0000-0000-000000000005', c_company, 'AD-005-IJ', '384853', false, '38485', '38', '381'),
    ('b1000000-0000-0000-0000-000000000006', c_company, 'BC-006-JK', '691234', false, '69123', '69', '691'),
    ('b1000000-0000-0000-0000-000000000007', c_company, 'CD-007-KL', '263625', false, '26362', '26', '261');

  -- -------------------------------------------------------------------------
  -- Prescripteur unique du cahier.
  --
  -- GENE Alain : cahier v03.00.00, consignes (p. 5) et mémento (p. 7). Le RPPS
  -- est celui de la révision 020101, qui en a corrigé la clé. Le SIRET de sa
  -- structure vient du plan de tests personnalisé et de lui seul : c'est la
  -- valeur à reporter en « identifiant structure » sur les factures papier.
  -- -------------------------------------------------------------------------
  insert into public.prescribers (
    id, company_id, first_name, last_name, am_number, rpps, specialty,
    structure_identifier, structure_identifier_kind
  )
  values (c_presc, c_company, 'Alain', 'GENE',
          '991005000', '11111119910', '01',
          '77777777201212', 'siret');

  -- -------------------------------------------------------------------------
  -- Caisse débitrice et organisme complémentaire.
  --
  -- Régime 01, caisse 348, centre 9881 : le régime « Caisse Centre Type » que
  -- les consignes imposent. C'est cette caisse qui décide du lot, jamais un
  -- libellé saisi à la main.
  -- -------------------------------------------------------------------------
  insert into public.health_funds (
    id, company_id, name, grand_regime, caisse, centre, department
  )
  values (c_fund, c_company, 'CNDA TESTS', '01', '348', '9881', '38');

  -- La C2S des cas 15, 15 Bis, 21 et 22. Son numéro d'organisme complémentaire
  -- n'est donné nulle part dans le package : la zone reste vide plutôt que de
  -- porter un numéro inventé, qui serait rejeté à la liquidation. À compléter
  -- avec le CNDA avant le dépôt des cas concernés.
  insert into public.mutuals (id, company_id, name)
  values (c_mutual, c_company, 'C2S');

  -- -------------------------------------------------------------------------
  -- Les trois bénéficiaires du cahier.
  --
  -- Le rang de naissance vaut 1 partout : « Pour les besoins des tests, le rang
  -- de naissance est valorisé à 1 » (consignes de saisie des factures).
  -- -------------------------------------------------------------------------
  insert into public.patients (
    id, company_id, first_name, last_name, city, record_status,
    nir, birth_date, birth_rank, address, postal_code,
    payment_center, am_grand_regime, am_caisse, am_centre,
    insurance_nature, rights_proof_kind
  )
  values
    ('b3000000-0000-0000-0000-000000000001', c_company, 'CINQUANTB', 'HOPITAL CNDA',
     'CASTELNAU LE LEZ', 'complet',
     '179026322041703', date '1979-02-01', 1, '515, AV. G. FRECHE', '34170',
     'CNDA TESTS', '01', '348', '9881', '10', '4'),
    ('b3000000-0000-0000-0000-000000000002', c_company, 'ONZE', 'HOPITAL CNDA',
     'CASTELNAU LE LEZ', 'complet',
     '275122622007501', date '1975-12-21', 1, '515, CHE. DU MAS DE ROCHET', '34170',
     'CNDA TESTS', '01', '348', '9881', '10', '4'),
    -- Cas 16 : maternité, et non maladie. La date présumée de grossesse
    -- (01/02/2025) n'a pas encore de colonne — elle sera saisie avec la
    -- prescription lorsque le champ existera.
    ('b3000000-0000-0000-0000-000000000003', c_company, 'DEUX', 'HOPITAL CNDA',
     'CASTELNAU LE LEZ', 'complet',
     '274032622005622', date '1974-03-15', 1, '515, CHE. DU MAS DE ROCHET', '34170',
     'CNDA TESTS', '01', '348', '9881', '30', '4');

  raise notice 'Société de recette CNDA prête : PS 992521013, 6 véhicules, 3 bénéficiaires.';
end
$cnda$;
