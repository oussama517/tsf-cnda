\echo '-- 38 : le module SEFi, isolé et éteint par défaut'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Il ne s'agit pas d'éprouver ce que SEFi sait faire — il ne sait presque rien
-- faire, et c'est voulu tant que le corpus est PROVISOIRE. Il s'agit d'éprouver
-- ce que SEFi ne peut PAS faire :
--
--   * il ne peut pas s'allumer tout seul ;
--   * il ne peut pas fermer la voie B2 ;
--   * il ne peut pas empêcher une opération B2 qui réussissait avant lui ;
--   * il ne peut pas écrire quoi que ce soit tant que le drapeau est baissé ;
--   * il ne peut pas prétendre implémenter une opération dont le contrat manque.
--
-- La dernière section est structurelle : elle vérifie qu'AUCUNE clé étrangère
-- du module n'est en `restrict`. Une seule suffirait à refuser une suppression
-- que le B2 accepte aujourd'hui, et ce serait un changement de son comportement.
-- ---------------------------------------------------------------------------

-- === Ce que voit un utilisateur ordinaire ==================================
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp uuid;
  r      record;
  v_b2   record;
  n      integer;
begin
  select app.current_company_id() into v_comp;
  assert v_comp is not null, 'La session de test doit avoir une société.';

  -- === Le drapeau est baissé, et il n'y a même pas de ligne ================
  select count(*) into n from public.sefi_settings where company_id = v_comp;
  assert n = 0, 'Aucun réglage SEFi ne doit exister par défaut.';

  select * into r from public.facturation_engine(v_comp) where provider = 'sefi';
  assert not r.available, 'Sans ligne de réglage, la voie SEFi est fermée.';
  assert r.reason like '%désactivée%', format('Motif inattendu : %s', r.reason);

  -- === La voie B2 est ouverte, et le reste ================================
  select * into v_b2 from public.facturation_engine(v_comp) where provider = 'b2';
  assert v_b2.available, 'La voie B2 doit être disponible en toutes circonstances.';
  assert v_b2.reason like '%repli%',
    'Le motif doit rappeler que la B2 est le mode de repli du système FTE.';

  -- === Les points d'accès sont cités, pas confirmés ========================
  select count(*) into n from public.sefi_endpoints;
  assert n = 2, format('Deux environnements attendus, %s trouvé(s).', n);
  select count(*) into n from public.sefi_endpoints where confirmed;
  assert n = 0, 'Aucune adresse ne peut être confirmée avant un appel réel.';
  select count(*) into n from public.sefi_endpoints where authorization_type <> '4';
  assert n = 0, 'SEL-MP-015 § 3.3 : le type de numéro d''autorisation est « 4 ».';

  -- === Le registre des opérations dit la vérité ============================
  select count(*) into n from public.sefi_operations where implemented;
  assert n = 0,
    'Aucune opération ne doit être marquée implémentée : aucune ne peut être appelée '
    || 'tant qu''il n''existe pas de fournisseur d''assertion.';

  select count(*) into n
  from public.sefi_operations
  where not implemented and btrim(blocking_reason) = '';
  assert n = 0, 'Une opération non implémentée doit dire pourquoi.';

  -- Les contrats réellement absents du package sont déclarés absents.
  select count(*) into n
  from public.sefi_operations
  where code in ('WS_BS1', 'WS_BS2', 'SCOR') and contract_present;
  assert n = 0,
    'WS_BS1, WS_BS2 et SCOR n''ont pas de contrat dans le package : le registre doit le dire.';

  -- Et ceux qui y sont le sont aussi.
  select count(*) into n
  from public.sefi_operations
  where code in ('WS_FT2', 'WS_FT3', 'WS_PEC1', 'WS_PL1', 'WS_PS1') and not contract_present;
  assert n = 0, 'Ces cinq opérations ont bien leur WSDL dans le package.';

  -- Les deux seules opérations obligatoires du parcours FEL.
  select count(*) into n from public.sefi_operations where mandatory;
  assert n = 3,
    format('WS_FT2, WS_FT3 et SCOR sont obligatoires ; %s ligne(s) marquée(s).', n);

  -- === Les natures de PJ ===================================================
  select count(*) into n from public.sefi_pj_natures;
  assert n = 11, format('Onze natures de PJ, %s trouvée(s).', n);
  select count(*) into n from public.sefi_pj_natures where code = 'FSNC' and for_fel;
  assert n = 0, 'La facture papier S3601 ne concerne que le flux B2.';

  -- === Un utilisateur ne journalise pas lui-même ==========================
  --
  -- La fonction n'est exécutable que par `service_role` : le journal SEFi est
  -- une pièce, pas un champ de saisie. Le refus attendu ici est donc un refus
  -- de PRIVILÈGE, et c'est le bon.
  assert test.raises(
    format(
      'select public.sefi_journaliser_appel(%L, ''WS_FT2'', ''op-1'', ''<x/>'')', v_comp)),
    'Un utilisateur authentifié ne doit pas pouvoir écrire dans le journal SEFi.';

  select count(*) into n
  from information_schema.role_routine_grants
  where grantee = 'authenticated'
    and routine_schema = 'public'
    and routine_name in ('sefi_journaliser_appel', 'sefi_journaliser_reponse',
                         'sefi_purger_echanges');
  assert n = 0, 'Ces trois fonctions n''appartiennent qu''au rôle de service.';
end
$$;
rollback;

-- === Ce que fait le service, drapeau levé ==================================
begin;
reset role;

do $$
declare
  v_comp    uuid;
  v_invoice uuid;
  v_ech     uuid;
  r         record;
  n         integer;
  v_row     public.sefi_exchanges;
begin
  select c.id into v_comp
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where p.id = 'c1000000-0000-0000-0000-000000000001';

  -- Une facture à nous, pour ne pas dépendre de ce que le seed contient.
  insert into public.invoices (company_id, number, kind, status, title, amount_cents)
  values (v_comp, 'SEFI-J-1', 'libre', 'brouillon', 'Facture de journal', 100)
  returning id into v_invoice;

  -- === Drapeau baissé : la journalisation refuse, nommément ===============
  assert test.raises(
    format(
      'select public.sefi_journaliser_appel(%L, ''WS_FT2'', ''op-0'', ''<x/>'')', v_comp),
    'sefi_desactive'),
    'Sans drapeau levé, aucun échange SEFi ne doit pouvoir être consigné.';

  -- === La voie B2 avant activation ========================================
  select * into r from public.facturation_engine(v_comp) where provider = 'b2';

  insert into public.sefi_settings (company_id, enabled, emitter_id, billing_ps_id)
  values (v_comp, true, '992521013', '992521013');

  -- === … et après. Rigoureusement identique ===============================
  declare v_apres record;
  begin
    select * into v_apres from public.facturation_engine(v_comp) where provider = 'b2';
    assert v_apres.available = r.available and v_apres.reason = r.reason,
      'Activer SEFi a changé l''état de la voie B2. C''est exactement ce qui est interdit.';
  end;

  select * into r from public.facturation_engine(v_comp) where provider = 'sefi';
  assert r.available, 'Le drapeau levé doit ouvrir la voie SEFi.';

  -- === Le journal =========================================================
  v_ech := public.sefi_journaliser_appel(
    v_comp, 'WS_FT2', 'urn:uuid:op-1', '<SE_SOUMISFACTRANSP/>', v_invoice);
  assert v_ech is not null, 'L''appel doit être consigné.';

  select * into v_row from public.sefi_exchanges where id = v_ech;
  assert v_row.technical_status = 'en_attente', 'Un appel sans réponse est en attente.';
  assert v_row.functional_status = 'en_attente', 'Idem côté fonctionnel.';
  assert v_row.invoice_id = v_invoice, 'La facture liée doit être conservée.';
  assert v_row.company_id = v_comp, 'La société liée doit être conservée.';
  assert v_row.attempt = 1, 'Le premier appel porte le rang 1.';
  assert v_row.environment = 'test', 'L''environnement suit le réglage.';

  -- La rétention, 27 mois par défaut.
  assert v_row.retain_until = (current_date + interval '27 months')::date,
    format('Rétention attendue à 27 mois, obtenue %s.', v_row.retain_until);

  -- === La réponse se consigne une fois ====================================
  perform public.sefi_journaliser_reponse(
    v_ech, '<SE_ARCV_FACTRANSP/>', 'succes', 'recevable');

  select * into v_row from public.sefi_exchanges where id = v_ech;
  assert v_row.response_raw = '<SE_ARCV_FACTRANSP/>', 'La réponse doit être conservée brute.';
  assert v_row.responded_at is not null, 'La date de réponse doit être posée.';
  assert v_row.functional_status = 'recevable', 'Le statut fonctionnel doit être consigné.';

  assert test.raises(
    format('select public.sefi_journaliser_reponse(%L, ''<autre/>'', ''succes'')', v_ech),
    'sefi_exchange_immutable'),
    'Une réponse déjà consignée ne se réécrit pas.';

  -- === Une erreur se consigne avec son code et sa sévérité ================
  v_ech := public.sefi_journaliser_appel(
    v_comp, 'WS_FT3', 'urn:uuid:op-2', '<SE_VALIDEFACTRANSP/>', v_invoice, 2::smallint);
  perform public.sefi_journaliser_reponse(
    v_ech, '<Fault/>', 'erreur_technique', 'refuse', 'siram_40',
    'Service temporairement indisponible', 'erreur');

  select * into v_row from public.sefi_exchanges where id = v_ech;
  assert v_row.error_code = 'siram_40', 'Le code d''erreur doit être conservé.';
  assert v_row.error_severity = 'erreur', 'La sévérité aussi.';
  assert v_row.attempt = 2, 'Le second appel du double appel porte le rang 2.';

  -- === L'historisation se désactive service par service ===================
  update public.sefi_settings set log_ws_ft2 = false where company_id = v_comp;
  assert public.sefi_journaliser_appel(v_comp, 'WS_FT2', 'urn:uuid:op-3', '<x/>') is null,
    'FTE05.05 : l''historisation doit être activable service par service.';
  assert public.sefi_journaliser_appel(v_comp, 'WS_FT3', 'urn:uuid:op-4', '<x/>') is not null,
    'Désactiver WS_FT2 ne doit pas désactiver WS_FT3.';
  update public.sefi_settings set log_ws_ft2 = true where company_id = v_comp;

  -- === Une opération inconnue est refusée =================================
  assert test.raises(
    format('select public.sefi_journaliser_appel(%L, ''WS_XX9'', ''o'', ''<x/>'')', v_comp),
    'sefi_operation_inconnue'),
    'Le registre des opérations fait autorité.';

  -- === Un échange ne se supprime pas avant sa date de rétention ===========
  assert test.raises(
    format('delete from public.sefi_exchanges where company_id = %L', v_comp),
    'sefi_exchange_immutable'),
    'Le journal est append-only.';

  -- === La purge ne prend que les périmés ==================================
  select count(*) into n from public.sefi_exchanges where company_id = v_comp;
  assert public.sefi_purger_echanges(v_comp) = 0,
    'Rien n''est périmé : la purge ne doit rien supprimer.';

  declare v_reste integer;
  begin
    select count(*) into v_reste from public.sefi_exchanges where company_id = v_comp;
    assert v_reste = n, 'La purge a supprimé des échanges non périmés.';
  end;

  -- === La conservation se rend compte =====================================
  select count(*) into n from public.sefi_conservation(v_comp);
  assert n >= 2, 'La conservation doit rendre une ligne par opération journalisée.';

  -- === L'état de préparation ==============================================
  select count(*) into n from public.sefi_readiness(v_comp) where not ready;
  assert n >= 3,
    'Assertion PS, SFG SCOR et corpus définitif manquent toujours : ils doivent le dire.';
  select count(*) into n
  from public.sefi_readiness(v_comp) where item = 'assertion_ps' and ready;
  assert n = 0, 'L''assertion PS ne peut pas être prête : la carte CPx n''est pas résolue.';
end
$$;
rollback;

-- === La supervision des PJ =================================================
begin;
reset role;

do $$
declare
  v_comp uuid;
  n      integer;
begin
  select c.id into v_comp
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where p.id = 'c1000000-0000-0000-0000-000000000001';

  insert into public.sefi_settings (company_id, enabled, pj_max_delay_hours)
  values (v_comp, true, 48);

  insert into public.sefi_pj_lots
    (company_id, lot_number, created_on, invoice_count, fe_kind, status, created_at)
  values
    (v_comp, '501', current_date - 5, 3, 'fel', 'non_emis', now() - interval '5 days'),
    (v_comp, '502', current_date,     2, 'fel', 'non_emis', now()),
    (v_comp, '001', current_date - 9, 1, 'b2',  'emis',     now() - interval '9 days');

  select count(*) into n from public.sefi_pj_retards(v_comp);
  assert n = 1, format('Un seul lot est en retard, %s remonté(s).', n);

  select count(*) into n from public.sefi_pj_retards(v_comp) where lot_number = '501';
  assert n = 1, 'Le lot en retard est le 501 : cinq jours pour un délai de 48 h.';

  -- Un lot déjà émis ne remonte pas, même vieux de neuf jours.
  select count(*) into n from public.sefi_pj_retards(v_comp) where lot_number = '001';
  assert n = 0, 'RG_FTE661 ne signale que les lots NON émis.';
end
$$;
rollback;

-- === Le B2 n'a rien perdu ==================================================
--
-- Une suppression de facture ou de lot qui réussissait avant ce module doit
-- continuer de réussir. Une clé étrangère en `restrict` posée par SEFi
-- l'empêcherait, et ce serait un changement de comportement du B2.
begin;
reset role;

do $$
declare
  v_comp    uuid;
  v_invoice uuid;
  v_batch   uuid;
  n         integer;
begin
  select c.id into v_comp
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where p.id = 'c1000000-0000-0000-0000-000000000001';

  insert into public.sefi_settings (company_id, enabled) values (v_comp, true);

  insert into public.invoices (company_id, number, kind, status, title, amount_cents)
  values (v_comp, 'SEFI-TEST-1', 'libre', 'brouillon', 'Facture jetable', 100)
  returning id into v_invoice;

  perform public.sefi_journaliser_appel(
    v_comp, 'WS_FT2', 'urn:uuid:op-suppr', '<x/>', v_invoice);

  -- La facture se supprime, exactement comme sans SEFi.
  delete from public.invoices where id = v_invoice;

  -- Et le journal survit, la facture devenue nulle.
  select count(*) into n
  from public.sefi_exchanges
  where company_id = v_comp and operation_id = 'urn:uuid:op-suppr' and invoice_id is null;
  assert n = 1,
    'La suppression d''une facture doit vider le lien sans détruire la pièce du journal.';

  -- Idem pour un lot de transmission.
  insert into public.transmission_batches (company_id, number) values (v_comp, 'LOT-SEFI-1')
  returning id into v_batch;

  insert into public.sefi_pj_lots
    (company_id, lot_number, created_on, invoice_count, fe_kind, batch_id)
  values (v_comp, '777', current_date, 1, 'b2', v_batch);

  delete from public.transmission_batches where id = v_batch;

  select count(*) into n
  from public.sefi_pj_lots where company_id = v_comp and lot_number = '777' and batch_id is null;
  assert n = 1, 'La suppression d''un lot B2 ne doit pas être empêchée par SEFi.';
end
$$;
rollback;

-- === Contrôles structurels =================================================
begin;
reset role;

do $$
declare
  r record;
  n integer;
  v_liste text;
begin
  -- === Aucune clé étrangère de SEFi VERS le B2 n'est bloquante ============
  --
  -- On ne regarde que celles qui VISENT une table du B2. Celles qui visent une
  -- table de référence de SEFi — `sefi_endpoints`, `sefi_operations`,
  -- `sefi_pj_natures` — peuvent rester en `no action` : elles protègent
  -- l'intégrité du module et ne peuvent bloquer aucune opération B2.
  select string_agg(
    format('%s.%s → %s', c.conrelid::regclass, c.conname, c.confrelid::regclass), ', ')
  into v_liste
  from pg_constraint c
  where c.contype = 'f'
    and c.conrelid::regclass::text like 'sefi\_%'
    and c.confrelid::regclass::text not like 'sefi\_%'
    and c.confdeltype not in ('c', 'n', 'd');  -- cascade, set null, set default
  assert v_liste is null,
    format('Ces clés étrangères SEFi bloqueraient une suppression du B2 : %s', v_liste);

  -- Et celles qui visent le B2 existent bien : sans elles, le contrôle
  -- ci-dessus passerait pour la mauvaise raison.
  select count(*) into n
  from pg_constraint c
  where c.contype = 'f'
    and c.conrelid::regclass::text like 'sefi\_%'
    and c.confrelid::regclass::text in ('companies', 'invoices', 'transmission_batches');
  assert n >= 5, format('Trop peu de liens vers le B2 pour que le contrôle ait du sens (%s).', n);

  -- === Toutes les tables du module ont RLS et au moins une policy =========
  select string_agg(t.tablename, ', ') into v_liste
  from pg_tables t
  join pg_class c on c.relname = t.tablename and c.relnamespace = 'public'::regnamespace
  where t.schemaname = 'public' and t.tablename like 'sefi\_%' and not c.relrowsecurity;
  assert v_liste is null, format('Tables SEFi sans RLS : %s', v_liste);

  select string_agg(t.tablename, ', ') into v_liste
  from pg_tables t
  where t.schemaname = 'public' and t.tablename like 'sefi\_%'
    and not exists (select 1 from pg_policies p
                    where p.schemaname = 'public' and p.tablename = t.tablename);
  assert v_liste is null, format('Tables SEFi sans policy : %s', v_liste);

  -- === Aucune écriture n'est ouverte au rôle `authenticated` ==============
  select string_agg(distinct table_name, ', ') into v_liste
  from information_schema.role_table_grants
  where grantee = 'authenticated'
    and table_schema = 'public' and table_name like 'sefi\_%'
    and privilege_type in ('INSERT', 'UPDATE', 'DELETE');
  assert v_liste is null,
    format('Le module SEFi ne s''écrit que par ses fonctions. Tables ouvertes : %s', v_liste);

  -- === Les fonctions du module ont un search_path figé ====================
  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
  where (ns.nspname = 'sefi' or (ns.nspname = 'public' and p.proname like 'sefi\_%'
                                 or p.proname = 'facturation_engine'))
    and p.prokind = 'f'
    and not exists (
      select 1 from unnest(coalesce(p.proconfig, '{}')) cfg where cfg like 'search_path=%');
  assert v_liste is null, format('Fonctions sans search_path figé : %s', v_liste);

  -- === Le module n'a ajouté aucune colonne aux tables du B2 ==============
  --
  -- Le drapeau vit dans `sefi_settings`, pas sur `companies`. On vérifie qu'il
  -- n'a pas migré ailleurs entre-temps.
  select count(*) into n
  from information_schema.columns
  where table_schema = 'public'
    and table_name in ('companies', 'invoices', 'transport_jobs', 'transmission_batches',
                       'transmission_files', 'transmissions', 'return_files')
    and column_name like '%sefi%';
  assert n = 0,
    'Aucune colonne SEFi ne doit apparaître sur une table du B2 : le drapeau vit dans sefi_settings.';

  -- === Aucune fonction SEFi n'appelle une fonction du moteur B2 ==========
  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'sefi'
    and p.prosrc ~ '(build_b2_file|b2_flow|record_transmission_attempt|import_return_file)';
  assert v_liste is null,
    format('Ces fonctions SEFi touchent au moteur B2 : %s', v_liste);
end
$$;
rollback;

\echo '   ok'
