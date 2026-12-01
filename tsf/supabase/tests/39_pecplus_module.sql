\echo '-- 39 : PEC+, isolé du B2 et de SEFi, éteint par défaut'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- PEC+ est le premier des trois modules qui soit RÉELLEMENT appelable : il
-- s'authentifie par identifiant et mot de passe Espace pro, pas par carte. Le
-- risque n'est donc plus qu'il ne marche pas, c'est qu'il en fasse trop.
--
-- Quatre choses se vérifient ici :
--
--   * il est éteint par défaut, et rien ne l'allume tout seul ;
--   * AUCUNE colonne ne peut accueillir un mot de passe — SEL-MP-010 § 3.1
--     interdit sa conservation sur un support non volatile, ce qu'est une base ;
--   * il n'écrit rien dans le B2, et ne bloque aucune suppression que le B2
--     accepte aujourd'hui ;
--   * ni le B2 ni SEFi ne changent de comportement quand il s'active.
-- ---------------------------------------------------------------------------

-- === Ce que voit un utilisateur ordinaire ==================================
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp uuid;
  n      integer;
  r      record;
begin
  select app.current_company_id() into v_comp;

  -- === Éteint, et sans même une ligne =====================================
  select count(*) into n from public.pecplus_settings where company_id = v_comp;
  assert n = 0, 'Aucun réglage PEC+ ne doit exister par défaut.';

  select count(*) into n from public.pecplus_readiness(v_comp) where item = 'drapeau' and ready;
  assert n = 0, 'Sans ligne de réglage, PEC+ est éteint.';

  -- === Les points d'accès sont cités, pas confirmés ========================
  select count(*) into n from public.pecplus_endpoints;
  assert n = 2, format('Deux environnements attendus, %s trouvé(s).', n);
  select count(*) into n from public.pecplus_endpoints where confirmed;
  assert n = 0, 'Aucune adresse ne peut être confirmée avant un appel réel.';
  select count(*) into n from public.pecplus_endpoints
   where soap_action <> 'urn:servicepecb2:4.0.1:calculer';
  assert n = 0, 'L''action SOAP est celle du WSDL, « 4.0.1 » comprise.';

  -- === Les référentiels du guide ==========================================
  select count(*) into n from public.pecplus_prestation_codes;
  assert n = 4, format('DE_PEC_007 admet quatre valeurs, %s trouvée(s).', n);
  select count(*) into n from public.pecplus_prestation_codes where code = 'TXI';
  assert n = 1, 'Le code taxi doit exister : TSF est un logiciel de spécialité 56.';

  select count(*) into n from public.pecplus_natures_assurance;
  assert n = 6, 'Six natures d''assurance sont nommées par DS_PEC_118.';
  select count(*) into n from public.pecplus_natures_assurance where returned;
  assert n = 4,
    'Le guide précise que seules 10, 13, 30 et 41 sont retournées dans cette version.';

  select count(*) into n from public.pecplus_situations;
  assert n = 5, 'CMU-C, AME et les trois contrats ACS.';
  select count(*) into n from public.pecplus_situations
   where code = 'CMU-C' and contract_type = '89';
  assert n = 1, 'La CMU-C porte le type de contrat 89.';

  select count(*) into n from public.pecplus_reglement_destinations;
  assert n = 3, 'DS_PEC_125 admet 00, 05 et 15.';

  -- === Le catalogue d'erreurs =============================================
  select count(*) into n from public.pecplus_errors where code = '999';
  assert n = 1, 'Le code de repli de l''annexe A1-3 doit exister.';
  select count(*) into n from public.pecplus_errors where code = '990' and fault_code = 'SSL';
  assert n = 1, 'L''erreur SSL de l''annexe A1-1 n''a pas de réponse SOAP.';
  select count(*) into n from public.pecplus_errors where code like 'pec\_ps\_%';
  assert n >= 25, format('Les erreurs métier de l''annexe A1-2 manquent (%s).', n);

  -- === La correspondance vers le B2 est là, en référence ==================
  select count(*) into n from public.pecplus_b2_mapping;
  assert n = 11, format('RG_LPS_343 donne onze correspondances, %s trouvée(s).', n);
  select * into r from public.pecplus_b2_mapping where pec_reference = 'DS_PEC_127';
  assert r.b2_record = '4A' and r.b2_position = '103-105',
    'Le taux se porte en type 4A, positions 103 à 105.';
  select * into r from public.pecplus_b2_mapping where pec_reference = 'DS_PEC_117';
  assert r.note like '%zéros à gauche%',
    'La précision (1) sur le cadrage du centre gestionnaire doit être conservée.';

  -- === Un utilisateur ne journalise pas lui-même ==========================
  select count(*) into n
  from information_schema.role_routine_grants
  where grantee = 'authenticated' and routine_schema = 'public'
    and routine_name in ('pecplus_journaliser_appel', 'pecplus_journaliser_reponse',
                         'pecplus_purger_traces');
  assert n = 0, 'Ces trois fonctions n''appartiennent qu''au rôle de service.';
end
$$;
rollback;

-- === Les contrôles d'entrée de SEL-MP-010 § 2.2.1 ==========================
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  n integer;
begin
  -- Un cas nominal ne remonte aucun écart.
  select count(*) into n from public.pecplus_controler_entree(
    current_date - 10, current_date - 5, 'TXI', date '1979-02-01');
  assert n = 0, 'Un cas nominal ne doit remonter aucun écart.';

  -- Date de réalisation antérieure à la prescription.
  select count(*) into n from public.pecplus_controler_entree(
    current_date - 5, current_date - 10, 'TXI', date '1979-02-01')
  where code = 'DE_PEC_005';
  assert n = 1, 'La prescription ne peut pas être postérieure à la réalisation.';

  -- Date de réalisation dans le futur.
  select count(*) into n from public.pecplus_controler_entree(
    current_date, current_date + 1, 'TXI', date '1979-02-01')
  where code = 'DE_PEC_006';
  assert n >= 1, 'La date de réalisation ne peut pas être postérieure au jour.';

  -- Forclusion : 2 ans + 3 mois.
  select count(*) into n from public.pecplus_controler_entree(
    (current_date - interval '3 years')::date, (current_date - interval '3 years')::date,
    'TXI', date '1979-02-01')
  where code = 'DE_PEC_006';
  assert n = 1, 'Le délai de forclusion de 2 ans et 3 mois doit être contrôlé.';

  -- Juste dans le délai : aucun écart de forclusion.
  select count(*) into n from public.pecplus_controler_entree(
    (current_date - interval '2 years' - interval '2 months')::date,
    (current_date - interval '2 years' - interval '2 months')::date,
    'TXI', date '1979-02-01');
  assert n = 0, format('Un transport dans le délai ne doit rien remonter (%s écart[s]).', n);

  -- Code prestation hors liste.
  select count(*) into n from public.pecplus_controler_entree(
    current_date - 1, current_date, 'BUS', date '1979-02-01')
  where code = 'DE_PEC_007';
  assert n = 1, 'Le code prestation doit valoir ABA, VSL, ABA/VSL ou TXI.';

  -- Prescription antérieure à la naissance.
  select count(*) into n from public.pecplus_controler_entree(
    date '1970-01-01', current_date, 'TXI', date '1979-02-01')
  where code = 'DE_PEC_005';
  assert n >= 1, 'La prescription ne peut pas précéder la naissance du bénéficiaire.';

  -- AT/MP sans date ni identifiant.
  select count(*) into n from public.pecplus_controler_entree(
    current_date - 1, current_date, 'TXI', date '1979-02-01', true)
  where code = 'DE_PEC_008/009';
  assert n = 1, 'En AT/MP, la date ou l''identifiant est obligatoire.';

  -- Date d'AT/MP sans indicateur.
  select count(*) into n from public.pecplus_controler_entree(
    current_date - 1, current_date, 'TXI', date '1979-02-01', false, current_date - 20)
  where code = 'DE_PEC_008/009';
  assert n = 1, 'Sans indicateur AT/MP, la date de l''AT/MP ne doit pas être renseignée.';
end
$$;
rollback;

-- === Le service, drapeau levé ==============================================
begin;
reset role;

do $$
declare
  v_comp uuid;
  v_req  uuid;
  v_row  public.pecplus_requests;
  n      integer;
  r      record;
begin
  select c.id into v_comp
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where p.id = 'c1000000-0000-0000-0000-000000000001';

  -- === Drapeau baissé : rien ne s'écrit ===================================
  assert test.raises(
    format('select public.pecplus_journaliser_appel(%L, ''m-0'', ''<x/>'')', v_comp),
    'pecplus_desactive'),
    'Sans drapeau levé, aucun appel PEC+ ne doit pouvoir être consigné.';

  -- === L'état des DEUX autres voies, avant activation ======================
  create temporary table avant on commit drop as
    select * from public.facturation_engine(v_comp);

  insert into public.pecplus_settings
    (company_id, enabled, espace_pro_login, authorization_number,
     software_name, software_version, software_instance)
  values (v_comp, true, '992512345', 'AUTORISATION-TEST',
          'TSF', '1.0', '11111111-2222-3333-4444-555555555555');

  -- === … et après. Rigoureusement identique ===============================
  select count(*) into n
  from public.facturation_engine(v_comp) apres
  join avant on avant.provider = apres.provider
  where avant.available is distinct from apres.available
     or avant.reason    is distinct from apres.reason;
  assert n = 0,
    'Activer PEC+ a changé l''état d''une voie de facturation. C''est interdit : '
    || 'PEC+ n''est pas une voie, c''est une aide qui précède la facture.';

  -- === Le journal =========================================================
  v_req := public.pecplus_journaliser_appel(
    v_comp, 'urn:uuid:m-1', '<SE_ACQMODALITEPECB2TRANSP/>',
    current_date - 2, current_date - 1, 'TXI', false, true, true, false);
  assert v_req is not null, 'L''appel doit être consigné.';

  select * into v_row from public.pecplus_requests where id = v_req;
  assert v_row.status = 'en_attente', 'Un appel sans réponse est en attente.';
  assert v_row.de_prestation_code = 'TXI', 'Le code prestation doit être conservé.';
  assert v_row.de_indic_ald, 'L''indicateur ALD doit être conservé.';
  assert v_row.environment = 'test', 'L''environnement suit le réglage.';
  assert v_row.retain_until = (current_date + interval '3 months')::date,
    format('L''export porte sur trois mois d''antériorité, obtenu %s.', v_row.retain_until);

  -- === La cohérence AT/MP est tenue par une contrainte, pas par du code ===
  assert test.raises(format(
    'insert into public.pecplus_requests (company_id, message_id, request_raw, '
    || 'de_indic_atmp, de_atmp_date, retain_until) values (%L, ''m-x'', ''<x/>'', '
    || 'false, current_date, current_date)', v_comp)),
    'Une date d''AT/MP sans indicateur doit être refusée par la base.';

  -- === La réponse se consigne une fois ====================================
  perform public.pecplus_journaliser_reponse(
    v_req, '<SE_MODALITEPECB2TRANSP/>', 'succes',
    '01', '261', '988', '10', null, '0', 'CMU-C', '89', 'M', '15', '4', 100, true, true);

  select * into v_row from public.pecplus_requests where id = v_req;
  assert v_row.ds_grand_regime = '01', 'Le code régime doit être conservé.';
  assert v_row.ds_taux = 100, 'Le taux doit être conservé.';
  assert v_row.ds_tp_amo, 'Le tiers payant AMO doit être conservé.';

  assert test.raises(
    format('select public.pecplus_journaliser_reponse(%L, ''<autre/>'', ''succes'')', v_req),
    'pecplus_request_immutable'),
    'Une réponse déjà consignée ne se réécrit pas.';

  assert test.raises(
    format('delete from public.pecplus_requests where company_id = %L', v_comp),
    'pecplus_request_immutable'),
    'Le journal est append-only.';

  -- === La proposition montre, elle n'écrit pas ============================
  select count(*) into n from public.pecplus_proposition(v_req);
  assert n = 11, format('Onze correspondances attendues, %s rendue(s).', n);

  select * into r from public.pecplus_proposition(v_req) where pec_reference = 'DS_PEC_117';
  assert r.valeur = '0988',
    format('RG_LPS_343 précision (1) : « 988 » doit se cadrer en « 0988 », obtenu « %s ».', r.valeur);

  select * into r from public.pecplus_proposition(v_req) where pec_reference = 'DS_PEC_125';
  assert r.valeur = '15', 'Le destinataire de règlement doit être proposé tel quel.';

  -- === Le fichier de traces ===============================================
  select count(*) into n from public.pecplus_traces(v_comp);
  assert n = 1, format('Une ligne de trace attendue, %s obtenue(s).', n);

  -- L'horodatage a la longueur fixe qu'exige § 3.4.
  select count(*) into n from public.pecplus_traces(v_comp)
   where length("DateHeureRequetePEC") <> 20;
  assert n = 0, 'AAAAMMJJhhmmssxxxxxx fait vingt caractères, toujours.';

  select count(*) into n from public.pecplus_traces(v_comp)
   where "IdentUtilisateur" = '992512345' and "DE_PEC_007_CodePrestation" = 'TXI'
     and "DS_PEC_130_IndicTPReglt" = 'OUI';
  assert n = 1, 'La trace doit reprendre l''identité, l''entrée et la sortie.';

  -- Traces débrayées : plus rien ne sort.
  update public.pecplus_settings set traces_enabled = false where company_id = v_comp;
  select count(*) into n from public.pecplus_traces(v_comp);
  assert n = 0, 'SEL-MP-010 § 3.4 : l''enregistrement des traces doit être débrayable.';
  update public.pecplus_settings set traces_enabled = true where company_id = v_comp;

  -- === Le nom du fichier ==================================================
  assert public.pecplus_nom_fichier_traces(v_comp, 1, date '2026-09-03')
    = 'PECTPIACS_traces_TSF_1.0_20260903_1_11111111-2222-3333-4444-555555555555.csv',
    format('Nom de fichier inattendu : %s',
           public.pecplus_nom_fichier_traces(v_comp, 1, date '2026-09-03'));

  -- === La purge ne prend que les périmés ==================================
  assert public.pecplus_purger_traces(v_comp) = 0, 'Rien n''est périmé.';
  select count(*) into n from public.pecplus_requests where company_id = v_comp;
  assert n = 1, 'La purge a supprimé un appel non périmé.';

  -- === L'état de préparation ==============================================
  select count(*) into n from public.pecplus_readiness(v_comp)
   where item = 'cadre_interoperabilite' and not ready;
  assert n = 1,
    'Le cadre d''interopérabilité CI-CNAMTS-DC v1.0.2 n''est pas dans le package : il faut le dire.';
end
$$;
rollback;

-- === Le délai de session est plafonné par la base ==========================
begin;
reset role;

do $$
declare v_comp uuid;
begin
  select c.id into v_comp
  from public.companies c join public.profiles p on p.company_id = c.id
  where p.id = 'c1000000-0000-0000-0000-000000000001';

  -- « Déconnexion automatique après 30 mn maximum d'inactivité ; la durée peut
  -- être paramétrable dans la limite des 30 mn. » La limite est une contrainte,
  -- pas un contrôle applicatif qu'on peut contourner.
  assert test.raises(format(
    'insert into public.pecplus_settings (company_id, session_timeout_minutes) '
    || 'values (%L, 45)', v_comp)),
    'Un délai d''inactivité au-delà de trente minutes doit être refusé par la base.';

  insert into public.pecplus_settings (company_id, session_timeout_minutes)
  values (v_comp, 30);
end
$$;
rollback;

-- === Le B2 et SEFi n'ont rien perdu ========================================
begin;
reset role;

do $$
declare
  v_comp uuid;
  v_job  uuid;
  n      integer;
begin
  select c.id into v_comp
  from public.companies c join public.profiles p on p.company_id = c.id
  where p.id = 'c1000000-0000-0000-0000-000000000001';

  insert into public.pecplus_settings (company_id, enabled) values (v_comp, true);

  select j.id into v_job from public.transport_jobs j where j.company_id = v_comp limit 1;

  perform public.pecplus_journaliser_appel(
    v_comp, 'urn:uuid:m-suppr', '<x/>', current_date - 1, current_date, 'TXI',
    false, false, false, false, null, '', v_job);

  -- Le transport se supprime, exactement comme sans PEC+.
  delete from public.transport_jobs where id = v_job;

  select count(*) into n from public.pecplus_requests
   where company_id = v_comp and message_id = 'urn:uuid:m-suppr' and transport_job_id is null;
  assert n = 1,
    'La suppression d''un transport doit vider le lien sans détruire la pièce du journal.';
end
$$;
rollback;

-- === Contrôles structurels =================================================
begin;
reset role;

do $$
declare
  n       integer;
  v_liste text;
begin
  -- === AUCUNE colonne ne peut accueillir un mot de passe ==================
  --
  -- C'est le contrôle le plus important du fichier. SEL-MP-010 § 3.1 interdit
  -- la conservation du couple identifiant/mot de passe sur un support non
  -- volatile ; une base de données en est un.
  select string_agg(format('%s.%s', table_name, column_name), ', ') into v_liste
  from information_schema.columns
  where table_schema = 'public' and table_name like 'pecplus\_%'
    and (column_name ~* 'password|passwd|mot_de_passe|secret|credential');
  assert v_liste is null,
    format('Ces colonnes pourraient accueillir un mot de passe : %s', v_liste);

  -- Et le mot de passe n'apparaît nulle part dans les définitions de fonctions.
  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where (ns.nspname = 'pecplus' or (ns.nspname = 'public' and p.proname like 'pecplus\_%'))
    and p.prosrc ~* 'password|mot_de_passe';
  assert v_liste is null,
    format('Ces fonctions manipulent un mot de passe : %s', v_liste);

  -- === Aucune clé étrangère de PEC+ ne bloque une suppression ailleurs ====
  select string_agg(
    format('%s.%s → %s', c.conrelid::regclass, c.conname, c.confrelid::regclass), ', ')
  into v_liste
  from pg_constraint c
  where c.contype = 'f'
    and c.conrelid::regclass::text like 'pecplus\_%'
    and c.confrelid::regclass::text not like 'pecplus\_%'
    and c.confdeltype not in ('c', 'n', 'd');
  assert v_liste is null,
    format('Ces clés étrangères PEC+ bloqueraient une suppression du B2 : %s', v_liste);

  select count(*) into n
  from pg_constraint c
  where c.contype = 'f' and c.conrelid::regclass::text like 'pecplus\_%'
    and c.confrelid::regclass::text in ('companies', 'transport_jobs', 'prescriptions');
  assert n >= 4, format('Trop peu de liens vers le B2 pour que le contrôle ait du sens (%s).', n);

  -- === RLS partout, et aucune écriture ouverte ============================
  select string_agg(t.tablename, ', ') into v_liste
  from pg_tables t
  join pg_class c on c.relname = t.tablename and c.relnamespace = 'public'::regnamespace
  where t.schemaname = 'public' and t.tablename like 'pecplus\_%' and not c.relrowsecurity;
  assert v_liste is null, format('Tables PEC+ sans RLS : %s', v_liste);

  select string_agg(t.tablename, ', ') into v_liste
  from pg_tables t
  where t.schemaname = 'public' and t.tablename like 'pecplus\_%'
    and not exists (select 1 from pg_policies p
                    where p.schemaname = 'public' and p.tablename = t.tablename);
  assert v_liste is null, format('Tables PEC+ sans policy : %s', v_liste);

  select string_agg(distinct table_name, ', ') into v_liste
  from information_schema.role_table_grants
  where grantee = 'authenticated' and table_schema = 'public'
    and table_name like 'pecplus\_%'
    and privilege_type in ('INSERT', 'UPDATE', 'DELETE');
  assert v_liste is null,
    format('PEC+ ne s''écrit que par ses fonctions. Tables ouvertes : %s', v_liste);

  -- === search_path figé ===================================================
  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where (ns.nspname = 'pecplus' or (ns.nspname = 'public' and p.proname like 'pecplus\_%'))
    and p.prokind = 'f'
    and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) cfg
                    where cfg like 'search_path=%');
  assert v_liste is null, format('Fonctions sans search_path figé : %s', v_liste);

  -- === PEC+ ne touche ni au B2 ni à SEFi ==================================
  select string_agg(format('%s.%s', table_name, column_name), ', ') into v_liste
  from information_schema.columns
  where table_schema = 'public'
    and table_name in ('companies', 'invoices', 'transport_jobs', 'prescriptions',
                       'transmission_batches', 'sefi_settings', 'sefi_exchanges')
    and column_name like '%pec%'
    -- Deux colonnes PRÉEXISTENT à ce module, et ce lot n'y touche ni l'une ni
    -- l'autre :
    --   * `prescriptions.pec_payload`, ajoutée par 20260829090100 pour le B2 ;
    --   * `sefi_settings.ws_pec1_enabled`, l'indicateur du service WS_PEC1 de
    --     SEFi — qui est un AUTRE service que PEC+ B2, sur un autre contrat.
    -- Les nommer plutôt que de rétrécir le motif rend le contrôle explicite :
    -- une TROISIÈME colonne le ferait échouer.
    and format('%s.%s', table_name, column_name) not in (
      'prescriptions.pec_payload', 'sefi_settings.ws_pec1_enabled');
  assert v_liste is null,
    format('Colonnes ajoutées par PEC+ sur une table du B2 ou de SEFi : %s', v_liste);

  -- Et les deux colonnes préexistantes n'ont pas bougé.
  select count(*) into n from information_schema.columns
  where table_schema = 'public'
    and (table_name, column_name) in
        (values ('prescriptions', 'pec_payload'), ('sefi_settings', 'ws_pec1_enabled'));
  assert n = 2, 'Les deux colonnes préexistantes doivent rester telles qu''elles étaient.';

  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'pecplus'
    and p.prosrc ~ '(build_b2_file|b2_flow|record_transmission_attempt|sefi_|sefi\.)';
  assert v_liste is null,
    format('Ces fonctions PEC+ touchent au B2 ou à SEFi : %s', v_liste);

  -- Et réciproquement : rien de SEFi ne connaît PEC+.
  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname in ('sefi', 'app') and p.prosrc ~ 'pecplus';
  assert v_liste is null, format('Ces fonctions du B2 ou de SEFi nomment PEC+ : %s', v_liste);
end
$$;
rollback;

\echo '   ok'
