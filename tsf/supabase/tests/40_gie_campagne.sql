\echo '-- 40 : campagne GIE VALID-PTV-001 v1.06, Autres PS'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Il éprouve ce que la campagne exige avant le premier envoi réel :
--
--   * le référentiel est celui du plan, à la lettre — BAL et numéros du § 3.1,
--     tests et BAL imposée du § 6.9, DN de l'annuaire en v1.06 ;
--   * la société CNDA est intouchable : le profil de campagne ne se pose que
--     sur une société dédiée, et la zone message CNDA reste « TSF 1.0 - HK
--     INVEST » pendant que celle de la campagne devient « TSF - HK INVEST » ;
--   * le certificat révoqué imposé par les tests 2 et 4 n'est servi QUE pour
--     eux, que vers 02997, qu'en mode test — et le sélecteur ordinaire ne le
--     voit jamais ;
--   * un 4000 est reconnu par ses en-têtes, comme ETS-DT-001 RG_PR600/602 le
--     prévoit ;
--   * la trace ne se réécrit pas, et dit le statut final de chaque exécution.
-- ---------------------------------------------------------------------------

begin;
reset role;

do $$
declare
  c_camp  constant uuid := 'e0000000-0000-0000-0000-000000000001';
  c_user  constant uuid := 'e1000000-0000-0000-0000-000000000001';
  c_cnda  constant uuid := 'c0000000-0000-0000-0000-000000000001';
  c_cnda_user constant uuid := 'c1000000-0000-0000-0000-000000000001';
  c_admin_b   constant uuid := '21000000-0000-0000-0000-000000000001';
  v_comp   public.companies;
  v_cnda   public.companies;
  r        record;
  n        integer;
  v_run    uuid;
  v_run2   uuid;
  v_batch1 uuid;
  v_batch2 uuid;
  v_ligne  text;
  v_imp    public.gie_campaign_imposed_certificates;
begin
  -- === Référentiel =========================================================
  select count(*) into n from public.gie_vl_mailboxes;
  assert n = 3, format('Trois BAL au § 3.1, %s trouvée(s).', n);
  assert (select numero_destinataire from public.gie_vl_mailboxes where bal = '01996@996.01.rss.fr')
         = '00000001000996', 'Numéro destinataire de 01996 : § 3.1.';
  assert (select numero_destinataire from public.gie_vl_mailboxes where bal = '02997@997.02.rss.fr')
         = '00000002000997', 'Numéro destinataire de 02997 : § 3.1.';

  select count(*) into n from public.gie_campaign_tests;
  assert n = 9, format('Neuf tests Autres PS, %s trouvé(s).', n);
  select count(*) into n from public.gie_campaign_tests
   where certificat_revoque and bal_imposee = '02997@997.02.rss.fr';
  assert n = 2, 'Les tests 6.9.1.2 et 6.9.1.4 imposent la BAL 02997.';
  select count(*) into n from public.gie_campaign_tests where conditionnel;
  assert n = 2, 'Les deux tests non chiffrés du § 6.9.2 sont conditionnels.';
  assert (select string_agg(code, ',' order by ordre) from public.gie_campaign_tests where ordre <= 7)
       = 'ANNUAIRE_CERTIFICAT,ANNUAIRE_LCR,IDENTIFIANT_LOGICIEL,AUTRES_PS_1,AUTRES_PS_2,AUTRES_PS_3,AUTRES_PS_4',
    'L''ordre d''exécution est celui demandé : annuaire, identifiant, puis 6.9.1.1 à 6.9.1.4.';

  assert (select dn_template from public.gie_directory_endpoints where id = 'validation_revocation')
       = 'cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr',
    'Le DN de la liste de révocation est celui de VALID-PTV-001 v1.06 § 5.6, au caractère près.';
  select count(*) into n from public.gie_directory_endpoints
   where environment = 'VALIDATION' and source like 'VALID-PTV-001 v1.06%';
  assert n = 2, 'Les deux accès de validation citent v1.06.';

  -- === Une société de campagne, dédiée =====================================
  insert into auth.users (id, email, email_confirmed_at, created_at, updated_at)
  values (c_user, 'campagne.gie@exemple.test', now(), now(), now());
  insert into public.companies (id, name, siret, address, postal_code, city)
  values (c_camp, 'HK INVEST CAMPAGNE GIE', '99999999900017', '1 rue du Test', '38000', 'Grenoble');
  insert into public.profiles (id, company_id, username, first_name, last_name, phone, role)
  values (c_user, c_camp, 'campagne', 'Test', 'Campagne', '06 00 00 00 00', 'admin');
  insert into auth.users (id, email, email_confirmed_at, created_at, updated_at)
  values ('e1000000-0000-0000-0000-000000000002', 'chauffeur.gie@exemple.test', now(), now(), now());
  insert into public.profiles (id, company_id, username, first_name, last_name, phone, role)
  values ('e1000000-0000-0000-0000-000000000002', c_camp, 'chauffeur-gie', 'Test', 'Chauffeur',
          '06 00 00 00 01', 'driver');

  select * into v_cnda from public.companies where id = c_cnda;
  assert app.b2_zone_message(v_cnda) = 'TSF 1.0 - HK INVEST',
    'Point de départ : la société CNDA porte « TSF 1.0 - HK INVEST ».';
end
$$;

-- === La société CNDA ne peut pas recevoir le profil de campagne ============
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;
do $$
begin
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''992521013'', ''CT'')',
    'campaign_company_not_dedicated'),
    'La société de recette CNDA, reconnue à TESTCNDA0100, ne doit jamais être reconfigurée pour la campagne — même sans facture ni lot.';
end
$$;

-- === Un chauffeur ne configure pas la société ==============================
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000002'); end $login$;
do $$
begin
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''992521013'', ''CT'')',
    'campaign_admin_required'),
    'Seul un administrateur pose le profil de campagne.';
end
$$;

-- === Une société ordinaire non plus ========================================
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;
do $$
begin
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''992521013'', ''CT'')',
    'campaign_company_not_dedicated'),
    'Une société qui porte déjà des factures n''est pas une société de campagne.';
  assert test.raises(
    format('select public.import_gie_campaign_revoked_certificate(%L, %L, %L, %L, %L, now(), now(), %L)',
           'AUTRES_PS_2', encode('\x3082AA'::bytea, 'base64'), 'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89',
           '7FC8', 'CN=02997@997.02.rss.fr', 'fourni par le GIE'),
    'campaign_company_required'),
    'Un certificat révoqué de campagne ne vit que dans la société de campagne — le mode test, que toute société a par défaut, n''y suffit pas.';
end
$$;

-- === La société de campagne ================================================
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  v_comp public.companies;
  r      record;
  n      integer;
begin
  -- Paramètres invalides : refusés, nommément.
  assert test.raises(
    'select public.gie_campaign_configure_company(''dre.1234567890.996.0@996.01.rss.fr'', ''992521013'', ''CT'')',
    'campaign_mailbox_unknown'),
    'La BAL AMC n''est pas une destination des Autres PS.';
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''12345'', ''CT'')',
    'campaign_ps_number_invalid'),
    'Le numéro de PS a neuf chiffres.';

  -- Réponse officielle du service Validation (14/09/2026) : émetteur 992521013,
  -- type émetteur TP, type destinataire CT. Rien d'autre n'est accepté.
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''123456789'', ''CT'')',
    'campaign_value_not_confirmed'),
    'Un numéro émetteur plausible mais non confirmé ne configure pas la campagne.';
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''992521013'', ''CP'')',
    'campaign_value_not_confirmed'),
    'Le type destinataire confirmé est CT, pas le CP de la recette CNDA.';
  assert test.raises(
    'select public.gie_campaign_configure_company(''01996@996.01.rss.fr'', ''992521013'', ''CT'', ''TE'')',
    'campaign_value_not_confirmed'),
    'Le type émetteur confirmé est TP.';

  v_comp := public.gie_campaign_configure_company('01996@996.01.rss.fr', '992521013', 'CT');

  -- Le numéro de certification du 17/09/2026 a remplacé TESTTSF.
  assert v_comp.gie_encryption_software_id = 'HKIN#TSF#1.40#L#1.0.0',
    format('X-SV_CHIFFREMENT attendu « HKIN#TSF#1.40#L#1.0.0 », obtenu « %s ».', v_comp.gie_encryption_software_id);
  assert v_comp.b2_emitter_type = 'TP' and v_comp.b2_recipient_type = 'CT' and v_comp.am_number = '992521013',
    'Émetteur et types : ceux que le service Validation a confirmés.';
  select * into r from public.gie_campaign_checks('AUTRES_PS_1') where controle = 'identite_emetteur';
  assert r.ok and r.detail like '%confirmés par le service Validation%', r.detail;
  select * into r from public.gie_campaign_checks('IDENTIFIANT_LOGICIEL') where controle = 'identifiant_chiffrement';
  assert r.ok and r.detail like '%HKIN#TSF#1.40#L#1.0.0%donné par le GIE%', r.detail;

  assert app.b2_zone_message(v_comp) = 'TSF - HK INVEST',
    format('Zone message de campagne attendue « TSF - HK INVEST », obtenue « %s ».', app.b2_zone_message(v_comp));
  assert app.b2_company_recipient_number(v_comp) = '00000001000996',
    'Le numéro destinataire est celui que la BAL 01996 attend (§ 3.1).';
  assert v_comp.b2_test_mode, 'La campagne tourne en mode test : certificats VALIDATION.';
  assert v_comp.b2_centre_informatique = '000', 'Centre 000, d''où 00000001000996.';
  assert v_comp.b2_agreement_number = 'HK INVEST',
    'Type 6 : la raison sociale de l''éditeur, pas le numéro générique du CNDA.';

  -- Les contrôles du test 6.9.1.1 : prêt localement, pas exécutable.
  select * into r from public.gie_campaign_readiness_by_test() where code = 'AUTRES_PS_1';
  assert r.pret_localement, 'Profil, zone message et BAL sont en place : le test est prêt localement.';
  assert not r.executable, 'Sans certificat ni passage par l''annuaire, rien ne part.';
  assert not exists (select 1 from unnest(r.parametres_manquants) p where p like '%Identifiant du logiciel%'),
    'L''identifiant de chiffrement est posé : il ne doit plus figurer parmi les paramètres manquants.';
  assert exists (select 1 from unnest(r.parametres_manquants) p where p like '%Aucun certificat de destinataire%'),
    'Le certificat de la BAL reste à acquérir (§ 5.5).';

  select * into r from public.gie_campaign_checks('AUTRES_PS_1') where controle = 'zone_message';
  assert r.ok, r.detail;
  select * into r from public.gie_campaign_checks('AUTRES_PS_1') where controle = 'bal_frontal_vl';
  assert r.ok and r.detail like '%01996@996.01.rss.fr%', r.detail;

  -- Routée vers 01996, la société ne peut pas passer le test 6.9.1.2.
  select * into r from public.gie_campaign_checks('AUTRES_PS_2') where controle = 'bal_frontal_vl';
  assert not r.ok and r.detail like '%impose 02997%', r.detail;

  -- Les tests non chiffrés : Validation a laissé la main le 15/09/2026.
  select * into r from public.gie_campaign_checks('AUTRES_PS_NC_1') where controle = 'test_demande';
  assert r.ok, 'Les tests du § 6.9.2 sont demandés depuis la réponse de Validation du 15/09/2026.';
  select * into r from public.gie_campaign_checks('AUTRES_PS_NC_2') where controle = 'test_demande';
  assert r.ok, 'Le test § 6.9.2.2 aussi.';
  -- Sans chiffrement, ni l'annuaire ni le certificat ne sont exigés.
  assert not exists (select 1 from public.gie_campaign_checks('AUTRES_PS_NC_1') c
                     where c.controle in ('annuaire_passe', 'certificat')),
    'Un flux en clair ne cherche aucun certificat.';

  -- Le test 5.5 attend les certificats d'autorité du § 5.3.
  select * into r from public.gie_campaign_checks('ANNUAIRE_CERTIFICAT') where controle = 'autorites_installees';
  assert not r.ok and r.categorie = 'externe', 'Sans AC installées, « signé par l''OSI » n''est pas vérifiable.';
  select * into r from public.gie_campaign_checks('ANNUAIRE_LCR') where controle = 'autorites_installees';
  assert not r.ok and r.detail like '%signature de la liste%',
    'La liste de révocation arrive par un annuaire en clair : sans AC, sa signature ne se vérifie pas.';

  -- === Le certificat révoqué imposé =======================================
  v_comp := public.gie_campaign_configure_company('02997@997.02.rss.fr', '992521013', 'CT');
  assert app.b2_company_recipient_number(v_comp) = '00000002000997',
    'Reconfigurée vers 02997, la société compose 00000002000997.';

  select * into r from public.gie_campaign_certificat_impose('AUTRES_PS_1', '02997@997.02.rss.fr');
  assert not r.retenu and r.motif like '%n''impose aucun certificat révoqué%',
    'Le test 6.9.1.1 chiffre avec le certificat ordinaire : aucune dérogation.';

  select * into r from public.gie_campaign_certificat_impose('AUTRES_PS_2', '02997@997.02.rss.fr');
  assert not r.retenu and r.motif like '%fournis avec le plan de tests%',
    'Sans certificat fourni par le GIE, rien n''est servi.';

  perform public.import_gie_campaign_revoked_certificate(
    'AUTRES_PS_2', encode('\x3082BEEF'::bytea, 'base64'),
    'AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89', '7FC8',
    'CN=02997@997.02.rss.fr', now() - interval '1 day', now() + interval '1 year',
    'Fourni par le GIE avec VALID-PTV-001 v1.06 (jeu de laboratoire)');

  select * into r from public.gie_campaign_certificat_impose('AUTRES_PS_2', '02997@997.02.rss.fr');
  assert not r.retenu and r.motif like '%chaîne de confiance%',
    'Sans autorité installée, même le certificat imposé ne se vérifie pas.';

  perform public.import_gie_certificate(
    'autorite', 'VALIDATION', '', 'CN=AC-FACTURATION-TEST', 'AC01', 'EMPREINTE-AC',
    now() - interval '1 year', now() + interval '5 years', encode('\x3082AC'::bytea, 'base64'));

  select * into r from public.gie_campaign_certificat_impose('AUTRES_PS_2', '02997@997.02.rss.fr');
  assert r.retenu, format('Tout est réuni : le certificat imposé doit être servi. %s', r.motif);
  assert r.derogation like 'VALID-PTV-001 v1.06 § 6.9.1.2%', 'La dérogation cite son paragraphe.';
  assert r.serial = '7FC8', 'C''est bien le certificat fourni par le GIE.';

  select * into r from public.gie_campaign_certificat_impose('AUTRES_PS_2', '01996@996.01.rss.fr');
  assert not r.retenu, 'Vers une autre BAL que 02997, aucune dérogation.';
  select * into r from public.gie_campaign_certificat_impose('AUTRES_PS_4', '02997@997.02.rss.fr');
  assert not r.retenu, 'Un certificat importé pour le test 2 ne sert pas au test 4.';

  -- Le sélecteur ordinaire ne voit jamais le certificat imposé.
  select * into r from app.certificat_chiffrement_actif('02997@997.02.rss.fr');
  assert not r.retenu and r.motif like 'Aucun certificat de destinataire%',
    'Le sélecteur ordinaire doit ignorer le certificat révoqué de campagne.';

  -- === Les exécutions de l'annuaire =======================================
  perform public.gie_campaign_record_directory_run(
    'ANNUAIRE_CERTIFICAT',
    'cn=02997@997.02.rss.fr,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr',
    'userCertificate', 'EMPREINTE-02997', true, 'conforme');
  perform public.gie_campaign_record_directory_run(
    'ANNUAIRE_LCR',
    'cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr',
    'certificateRevocationList', 'EMPREINTE-LCR', true, 'conforme');

  select * into r from public.gie_campaign_checks('AUTRES_PS_2') where controle = 'annuaire_passe';
  assert r.ok, format('Les tests 5.5 et 5.6 sont passés pour 02997 : %s', r.detail);

  assert test.raises(
    'select public.gie_campaign_record_directory_run(''AUTRES_PS_1'', '''', '''', '''', true, '''')',
    'campaign_test_mismatch'),
    'Une exécution d''envoi ne s''enregistre pas comme une exécution d''annuaire.';
end
$$;

-- === La trace ==============================================================
reset role;
do $$
declare
  c_camp constant uuid := 'e0000000-0000-0000-0000-000000000001';
begin
  insert into public.transmission_batches (id, company_id, number)
  values ('e2000000-0000-0000-0000-000000000001', c_camp, 'GIE-001'),
         ('e2000000-0000-0000-0000-000000000002', c_camp, 'GIE-002');
end
$$;

set local role authenticated;
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  v_run1 uuid;
  v_run2 uuid;
  r      record;
begin
  v_run1 := public.gie_campaign_record_send_run(
    'AUTRES_PS_2', 'e2000000-0000-0000-0000-000000000001', 'jeton-apercu-1',
    '02997@997.02.rss.fr', '000001', 'GIE-001.b2', false, true, 'IRISTEST/B2', 'ID-LABO',
    'AB:CD:EF:01', '7FC8', 'VALID-PTV-001 v1.06 § 6.9.1.2 : chiffrement volontaire', true, '', '', '<m1@labo>');
  v_run2 := public.gie_campaign_record_send_run(
    'AUTRES_PS_1', 'e2000000-0000-0000-0000-000000000002', 'jeton-apercu-2',
    '01996@996.01.rss.fr', '000002', 'GIE-002.b2', false, true, 'IRISTEST/B2', 'ID-LABO',
    '11:22:33:44', '01AA', '', true, '', '', '<m2@labo>');

  select * into r from public.gie_campaign_trace where run_id = v_run2;
  assert r.statut_final like 'émis — en attente%', r.statut_final;
  assert r.resultat_smtp = 'accepté par le relais SMTP', r.resultat_smtp;
  assert r.identifiant_fichier_b2 = '000002' and r.bal_destinataire = '01996@996.01.rss.fr'
     and r.compression = false and r.chiffrement = true and r.certificat_empreinte = '11:22:33:44',
    'La trace porte tout ce que l''envoi a employé.';

  -- La trace ne se réécrit pas.
  assert test.raises(format('update public.gie_campaign_runs set bal = ''x'' where id = %L', v_run1)),
    'Un utilisateur ne peut pas réécrire une trace.';
  perform set_config('test.run1', v_run1::text, true);
  perform set_config('test.run2', v_run2::text, true);
end
$$;

-- Le frontal répond : un 4000 sur le lot 1, un avis de remise sur le lot 2.
reset role;
do $$
declare
  c_camp constant uuid := 'e0000000-0000-0000-0000-000000000001';
begin
  insert into public.return_files (company_id, kind, reference, filename, content, sha256, batch_id, received_at)
  values
    (c_camp, 'message_service', '4000', 'rejet.txt', 'CODE_REJET = 4000',
     encode(extensions.digest('rejet-4000-labo', 'sha256'), 'hex'),
     'e2000000-0000-0000-0000-000000000001', clock_timestamp()),
    (c_camp, 'avis_remise', '', 'dsn.txt', 'Action: delivered',
     encode(extensions.digest('avis-remise-labo', 'sha256'), 'hex'),
     'e2000000-0000-0000-0000-000000000002', clock_timestamp());

  -- Même le propriétaire ne réécrit pas la trace hors confirmation.
  assert test.raises(
    format('update public.gie_campaign_runs set smtp_code = ''X'' where id = %L', current_setting('test.run1')),
    'campaign_run_immutable'),
    'La trace est append-only.';
  assert test.raises(
    format('delete from public.gie_campaign_runs where id = %L', current_setting('test.run1')),
    'campaign_run_immutable'),
    'Une trace ne se supprime pas.';
end
$$;

set local role authenticated;
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  r record;
begin
  select * into r from public.gie_campaign_trace where run_id = current_setting('test.run1')::uuid;
  assert r.test = 'AUTRES_PS_2', 'La trace nomme le test par son code : c''est par lui que le renvoi retrouve son 4000.';
  assert r.message_service_code = '4000', 'Le 4000 est rattaché à l''exécution.';
  assert r.statut_final like 'message de service 4000 reçu%— attendu par le test',
    format('Statut attendu : 4000 attendu par le test ; obtenu « %s ».', r.statut_final);

  select * into r from public.gie_campaign_trace where run_id = current_setting('test.run2')::uuid;
  assert r.statut_final = 'remis — acceptation à confirmer par Validation', r.statut_final;

  -- La confirmation de Validation : c'est elle, pas un ARL, qui établit la réussite.
  assert test.raises(
    format('select public.gie_campaign_confirm(%L, '''')', current_setting('test.run2')),
    'campaign_confirmation_required'),
    'Une confirmation dit qui a confirmé, et comment.';
  perform public.gie_campaign_confirm(current_setting('test.run2')::uuid,
    'Acceptation constatée sur le frontal VL par l''interlocuteur Validation (courriel du jour).');
  select * into r from public.gie_campaign_trace where run_id = current_setting('test.run2')::uuid;
  assert r.statut_final like 'accepté par le frontal — confirmé par Validation le%', r.statut_final;

  assert test.raises(
    format('select public.gie_campaign_confirm(%L, ''encore'')', current_setting('test.run2')),
    'campaign_run_immutable'),
    'Une confirmation ne se pose qu''une fois.';
end
$$;

-- === Les messages de service, par leurs en-têtes ===========================
do $$
declare
  r record;
begin
  select * into r from public.classify_return_file(
    'piece.bin', 'MDAwQ1AgICAg',
    'IR/992521013/20260914101010000001/00001',
    jsonb_build_object(
      'Content-Description', 'SERVICE/REJET_CHIFFREMENT',
      'Subject', 'IR/2026/20260914101512000042/4000',
      'Content-Type', 'Application/EDI-consent'));
  assert r.kind = 'message_service', format('RG_PR600 : SERVICE en premier sous-champ ; obtenu %s.', r.kind);
  assert r.reference = '4000', format('RG_PR602 : code rejet au 4e sous-champ du sujet ; obtenu « %s ».', r.reference);
  assert r.rationale like '%REJET_CHIFFREMENT%' and r.rationale like '%rejet de chiffrement%', r.rationale;

  -- Sans code dans le sujet : message de service, référence vide.
  select * into r from public.classify_return_file('x', 'y', '',
    jsonb_build_object('Content-Description', 'SERVICE/REJET_SMTP', 'Subject', 'IR/2026/20260914101512000042'));
  assert r.kind = 'message_service' and r.reference = '', 'Un message de service sans code reste reconnu.';

  -- Le comportement antérieur reste entier.
  select * into r from public.classify_return_file('retour_2111.txt', 'z');
  assert r.kind = 'message_service' and r.reference = '2111', 'La référence 2111 par nom de fichier reste reconnue.';
  select * into r from public.classify_return_file('rsp_531.txt', 'z');
  assert r.kind = 'rsp' and r.reference = '531', 'Le RSP 531 par nom de fichier reste reconnu.';
  select * into r from public.classify_return_file('x', 'Action: failed',  '',
    jsonb_build_object('Content-Type', 'multipart/report; report-type=delivery-status',
                       'Content-Description', 'SERVICE/REJET_SMTP'));
  assert r.kind = 'avis_non_remise', 'L''avis d''acheminement passe toujours en premier.';
  select * into r from public.classify_return_file('x', 'y');
  assert r.kind = 'inconnu', 'Sans signal, le retour reste inconnu.';

  -- Une valeur hors format dans le sujet n'est pas prise pour un code.
  select * into r from public.classify_return_file('x', 'y', '',
    jsonb_build_object('Content-Description', 'SERVICE/REJET_FICHIER', 'Subject', 'IR/2026/2026/ABCD'));
  assert r.reference = '', 'Un code rejet est numérique ; « ABCD » n''en est pas un.';
end
$$;

-- === Un 4000 relevé, de l'import jusqu'à la trace ==========================
--
-- Le chemin réel : la relève transmet le brut ET ses en-têtes, l'import classe
-- et rattache par In-Reply-To (RG_PR601), la trace dit que le 4000 était
-- attendu. Le message reprend la structure de l'exemple de l'annexe A3-2.
reset role;
do $$
declare
  c_camp constant uuid := 'e0000000-0000-0000-0000-000000000001';
begin
  insert into public.transmission_batches (id, company_id, number)
  values ('e2000000-0000-0000-0000-000000000003', c_camp, 'GIE-003');
  insert into public.transmissions
    (company_id, batch_id, transport, attempt_number, status, content_sha256, smtp_subject)
  values (c_camp, 'e2000000-0000-0000-0000-000000000003', 'smtp_cnda', 1, 'accepte',
          repeat('a', 64), 'IR/2026/20260914101010000003/00003');
end
$$;

set local role authenticated;
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  v_run  uuid;
  v_brut text := concat_ws(E'\n',
    'Date: Mon, 14 Sep 2026 10:15:12 +0200',
    'Message-Id: <IR/2026/20260914101512000044/4000@frontal-vl>',
    'In-Reply-To: IR/2026/20260914101010000003/00003',
    'Subject: IR/2026/20260914101512000044/4000',
    'From: 02997@997.02.rss.fr',
    'Content-Type: Application/EDI-consent',
    'Content-Description: SERVICE/REJET_CHIFFREMENT',
    'Content-Transfer-Encoding: BASE64',
    '',
    'Q09ERV9SRUpFVCA9IDQwMDA=');
  v_ret  public.return_files;
  r      record;
begin
  v_run := public.gie_campaign_record_send_run(
    'AUTRES_PS_4', 'e2000000-0000-0000-0000-000000000003', 'jeton-apercu-3',
    '02997@997.02.rss.fr', '000003', 'GIE-003.b2', true, true, 'IRISTEST/B2/Z', 'ID-LABO',
    'AB:CD:EF:02', '7FC9', 'VALID-PTV-001 v1.06 § 6.9.1.4 : chiffrement volontaire', true, '', '', '<m3@labo>');
  assert (select transmission_id is not null from public.gie_campaign_runs where id = v_run),
    'L''exécution se rattache à la tentative consignée pour le lot.';

  -- Ce que db.enregistrerRetour() envoie : le brut, le sujet cité, les en-têtes.
  v_ret := public.import_return_file(
    'IR/2026/20260914101512000044/4000', v_brut, null, '',
    'IR/2026/20260914101010000003/00003',
    jsonb_build_object(
      'Subject', 'IR/2026/20260914101512000044/4000',
      'In-Reply-To', 'IR/2026/20260914101010000003/00003',
      'Content-Type', 'Application/EDI-consent',
      'Content-Description', 'SERVICE/REJET_CHIFFREMENT'));

  assert v_ret.kind = 'message_service', format('Le 4000 est un message de service, obtenu « %s ».', v_ret.kind);
  assert v_ret.reference = '4000', format('Code rejet 4000 attendu, obtenu « %s ».', v_ret.reference);
  assert v_ret.batch_id = 'e2000000-0000-0000-0000-000000000003',
    'RG_PR601 : le 4000 se rattache au lot par le sujet du message aller.';

  select * into r from public.gie_campaign_trace where run_id = v_run;
  assert r.message_service_code = '4000' and r.statut_final like '%— attendu par le test',
    format('La trace doit dire que le 4000 était attendu : « %s ».', r.statut_final);
  assert r.compression and r.chiffrement and r.bal_destinataire = '02997@997.02.rss.fr',
    'Le test 6.9.1.4 est compressé, chiffré, vers 02997.';
end
$$;

-- === Un 4000 SIGNÉ, tel que le frontal de Validation l'envoie =============
--
-- Le 15/09/2026, les deux 4000 réels sont arrivés signés (ETS-DT-001
-- § 5.1.1.2) : leur description « SERVICE/REJET_CHIFFREMENT » est dans
-- l'entité signée, et les en-têtes du message n'offrent que le sujet et
-- In-Reply-To. Ils étaient entrés en « inconnu ». En-têtes repris des vrais.
reset role;
do $$
declare
  c_camp constant uuid := 'e0000000-0000-0000-0000-000000000001';
begin
  insert into public.transmission_batches (id, company_id, number)
  values ('e2000000-0000-0000-0000-000000000004', c_camp, 'GIE-004');
  insert into public.transmissions
    (company_id, batch_id, transport, attempt_number, status, content_sha256, smtp_subject)
  values (c_camp, 'e2000000-0000-0000-0000-000000000004', 'smtp_cnda', 1, 'accepte',
          repeat('b', 64), 'IR/00000992521013/2026091520514408886/00001');
end
$$;

set local role authenticated;
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  c_aller   constant text := 'IR/00000992521013/2026091520514408886/00001';
  v_entetes jsonb := jsonb_build_object(
    'Subject', 'IR/00000992521013/2026091522520170936/4000',
    'In-Reply-To', 'IR/00000992521013/2026091520514408886/00001',
    'From', '02997@997.02.rss.fr',
    'Content-Type', 'application/x-pkcs7-mime; smime-type=signed-data; name="smime.p7m"');
  v_brut text := concat_ws(E'\n',
    'Date: Tue, 15 Sep 2026 22:52:20 +0200 (CEST)',
    'In-Reply-To: IR/00000992521013/2026091520514408886/00001',
    'Subject: IR/00000992521013/2026091522520170936/4000',
    'From: 02997@997.02.rss.fr',
    'Content-Type: application/x-pkcs7-mime; smime-type=signed-data; name="smime.p7m"',
    '',
    'MIAGCSqGSIb3DQEHAqCAMIACAQExCzAJBgUrDgMCGgUAMIAGCSqGSIb3DQEHAaCAJIAEggKo');
  v_ret public.return_files;
  r     record;
begin
  v_ret := public.import_return_file('smime.p7m', v_brut, null, '', c_aller, v_entetes);
  assert v_ret.kind = 'message_service', format('Un 4000 signé est un message de service, obtenu « %s ».', v_ret.kind);
  assert v_ret.reference = '4000', format('RG_PR602 : code rejet 4000 attendu, obtenu « %s ».', v_ret.reference);
  assert v_ret.batch_id = 'e2000000-0000-0000-0000-000000000004',
    'RG_PR601 : le 4000 signé se rattache au lot par le sujet du message aller.';

  select * into r from public.classify_return_file('smime.p7m', v_brut, c_aller, v_entetes);
  assert r.confidence = 'In-Reply-To et code rejet du sujet', r.confidence;
  assert r.rationale like '%signé%' and r.rationale like '%rejet de chiffrement%', r.rationale;

  -- Le code seul ne suffit pas : un retour qui ne cite aucun de nos envois
  -- n'est pas un message de service.
  select * into r from public.classify_return_file('smime.p7m', v_brut,
    'IR/00000992521013/2026091599999999999/00001', v_entetes);
  assert r.kind = 'inconnu' and r.reference = '',
    format('Sans envoi cité, un code au sujet ne fait pas un message de service : %s / %s.', r.kind, r.reference);

  -- Notre propre sujet aller porte cinq chiffres : ce n'est pas un code rejet.
  select * into r from public.classify_return_file('x', 'y', c_aller,
    jsonb_build_object('Subject', c_aller));
  assert r.kind = 'inconnu' and r.reference = '',
    'Le nombre de factures du sujet aller n''est pas un code rejet.';

  -- Le 1062 et le 2030 réels, non signés, restent reconnus par leur description.
  select * into r from public.classify_return_file('x', 'y', c_aller,
    jsonb_build_object('Subject', 'IR/00000992521013/2026091521300970935/2030',
                       'Content-Description', 'SERVICE/REJET_FICHIER'));
  assert r.kind = 'message_service' and r.reference = '2030'
     and r.confidence = 'In-Reply-To et description de contenu', r.confidence;
end
$$;

-- === Contrôle du fichier contre la BAL ====================================
reset role;
do $$
declare
  c_camp constant uuid := 'e0000000-0000-0000-0000-000000000001';
  v_l0   text;
begin
  -- Un fichier figé quand la société routait vers 01996 : numéro 00000001000996.
  v_l0 := rpad(rpad('000TP992521013', 25) || 'CT00000001000996', 91) || rpad('TSF - HK INVEST', 37);
  insert into public.transmission_files (batch_id, company_id, filename, content, sha256, record_count, total_cents)
  values ('e2000000-0000-0000-0000-000000000002', c_camp, 'GIE-002.b2', v_l0 || E'\n',
          encode(extensions.digest(v_l0, 'sha256'), 'hex'), 1, 0);
end
$$;

set local role authenticated;
do $login$ begin perform test.login('e1000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  r record;
begin
  -- La société route aujourd'hui vers 02997 : le fichier ne désigne plus la même caisse.
  select * into r from public.gie_campaign_checks('AUTRES_PS_1', 'e2000000-0000-0000-0000-000000000002')
   where controle = 'fichier_destinataire';
  assert not r.ok and r.detail like '%00000001000996%' and r.detail like '%00000002000997%',
    format('Fichier et enveloppe doivent désigner la même caisse : %s', r.detail);

  select * into r from public.gie_campaign_checks('AUTRES_PS_1', 'e2000000-0000-0000-0000-000000000002')
   where controle = 'fichier_zone_message';
  assert r.ok, r.detail;
end
$$;

-- === La société CNDA n'a pas bougé =========================================
reset role;
do $$
declare
  v_cnda public.companies;
begin
  select * into v_cnda from public.companies where id = 'c0000000-0000-0000-0000-000000000001';
  assert app.b2_zone_message(v_cnda) = 'TSF 1.0 - HK INVEST',
    'La société CNDA garde sa zone message : la campagne GIE ne l''a pas touchée.';
  assert v_cnda.b2_agreement_number = 'TESTCNDA0100', 'Le numéro d''agrément CNDA est intact.';
  assert coalesce(v_cnda.b2_settings ->> 'campagne', '') = '', 'La société CNDA n''est pas marquée campagne.';
  assert coalesce(v_cnda.gie_encryption_software_id, '') = '',
    'L''identifiant de chiffrement de campagne ne se pose jamais sur la société CNDA.';
  assert (select count(*) from public.gie_campaign_parameters
          where cle in ('numero_emetteur', 'type_emetteur', 'type_destinataire', 'bal_premier_test')
            and source like 'Réponse officielle du service Validation du GIE, 14/09/2026%') = 4,
    'Les quatre valeurs confirmées le 14/09 sont en référentiel, chacune avec sa source.';
  assert (select p.source from public.gie_campaign_parameters p where p.cle = 'identifiant_logiciel_chiffrement')
           like 'Service Validation du GIE (Cyril THOMAS), 17/09/2026 : « voici votre N° de certification%',
    'Le numéro de certification porte sa source : la réponse du 17/09/2026.';
  -- « # » entre dans l'alphabet de l'identifiant ; ce qui casserait l'en-tête SMTP, non.
  assert test.raises($q$update public.companies set gie_encryption_software_id = 'HKIN#TSF: 1.40'
                        where id = 'c0000000-0000-0000-0000-000000000001'$q$),
    'Un deux-points ou un espace casserait l''en-tête X-SV_CHIFFREMENT : refusé.';
  assert (v_cnda.b2_settings ->> 'caisse') = '348', 'Son routage vers 01348 est intact.';
end
$$;

-- === Contrôles structurels =================================================
do $$
declare
  v_liste text;
begin
  select string_agg(t.tablename, ', ') into v_liste
  from pg_tables t
  join pg_class c on c.relname = t.tablename and c.relnamespace = 'public'::regnamespace
  where t.schemaname = 'public'
    and (t.tablename like 'gie\_campaign\_%' or t.tablename = 'gie_vl_mailboxes')
    and not c.relrowsecurity;
  assert v_liste is null, format('Tables de campagne sans RLS : %s', v_liste);

  select string_agg(distinct table_name, ', ') into v_liste
  from information_schema.role_table_grants
  where grantee = 'authenticated' and table_schema = 'public'
    and (table_name like 'gie\_campaign\_%' or table_name = 'gie_vl_mailboxes')
    and privilege_type in ('INSERT', 'UPDATE', 'DELETE');
  assert v_liste is null, format('La campagne ne s''écrit que par ses fonctions. Ouvertes : %s', v_liste);

  select string_agg(p.proname, ', ') into v_liste
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname in ('public', 'app')
    and (p.proname like 'gie\_campaign\_%' or p.proname in ('import_gie_campaign_revoked_certificate',
                                                              'service_message_code', 'classify_return_file'))
    and p.prokind = 'f'
    and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) cfg where cfg like 'search_path=%');
  assert v_liste is null, format('Fonctions sans search_path figé : %s', v_liste);
end
$$;
rollback;

\echo '   ok'
