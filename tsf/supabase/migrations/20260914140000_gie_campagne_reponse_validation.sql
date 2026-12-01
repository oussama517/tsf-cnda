-- =============================================================================
-- 20260914140000_gie_campagne_reponse_validation
-- La réponse officielle du service Validation du GIE, pour la campagne
-- VALID-PTV-001 v1.06, posée dans le référentiel de campagne.
-- Rollback : supabase/rollback/20260914140000_gie_campagne_reponse_validation.sql
--
-- CE QUE LE GIE A RÉPONDU (14/09/2026)
--
--   * X-SV_CHIFFREMENT = TESTTSF, pour la campagne de validation. Le numéro de
--     production le remplacera SEULEMENT après réussite de la campagne : il
--     n'est ni connu, ni prévu ici ;
--   * numéro émetteur 992521013 conservé pour le premier test — son ajout au
--     frontal est demandé en parallèle, un premier essai dira s'il passe ;
--   * type émetteur TP, type destinataire CT, destination 01996@996.01.rss.fr.
--
-- CE QUE CELA CHANGE
--
-- Les valeurs cessent d'être « à confirmer » : la configuration de la société de
-- campagne n'accepte plus qu'elles, pose l'identifiant de chiffrement, et les
-- contrôles les comparent aux valeurs portées par la société.
--
-- CE QUE CELA NE TOUCHE PAS
--
-- Le moteur B2, la société CNDA, et toute société sans profil de campagne :
-- seule `gie_campaign_configure_company()` pose ces valeurs, et elle refuse la
-- société de recette CNDA. Migration additive : aucune table supprimée, aucune
-- donnée effacée.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. Les valeurs confirmées, chacune sourcée.
-- ---------------------------------------------------------------------------
insert into public.gie_campaign_parameters (cle, valeur, source) values
  ('identifiant_logiciel_chiffrement', 'TESTTSF',
   'Réponse officielle du service Validation du GIE, 14/09/2026 : X-SV_CHIFFREMENT = TESTTSF pour la campagne de validation ; remplacé par le numéro de production seulement après réussite de la campagne'),
  ('numero_emetteur', '992521013',
   'Réponse officielle du service Validation du GIE, 14/09/2026 : numéro émetteur conservé pour le premier test, son ajout au frontal VL étant demandé en parallèle'),
  ('type_emetteur', 'TP',
   'Réponse officielle du service Validation du GIE, 14/09/2026'),
  ('type_destinataire', 'CT',
   'Réponse officielle du service Validation du GIE, 14/09/2026 ; VALID-PTV-001 v1.06 § 6.3.1'),
  ('bal_premier_test', '01996@996.01.rss.fr',
   'Réponse officielle du service Validation du GIE, 14/09/2026 : destination du premier test')
on conflict (cle) do update set valeur = excluded.valeur, source = excluded.source;

-- ---------------------------------------------------------------------------
-- 2. La configuration de la société de campagne n'accepte que ces valeurs.
--
-- Même signature qu'avant. Les contrôles de forme passent d'abord, puis la
-- comparaison aux valeurs confirmées : un numéro plausible mais non confirmé
-- ferait partir le premier test avec un émetteur que le frontal ne connaît pas.
-- La BAL n'est pas figée : les tests 6.9.1.2 et 6.9.1.4 imposent 02997.
-- ---------------------------------------------------------------------------
create or replace function public.gie_campaign_configure_company(
  p_bal            text,
  p_ps_number      text,
  p_recipient_type text,
  p_emitter_type   text default 'TP'
)
returns public.companies
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company   public.companies;
  v_bal       public.gie_vl_mailboxes;
  v_logiciel  text;
  v_editeur   text;
  v_emetteur  text;
  v_type_em   text;
  v_type_dest text;
  v_ident     text;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  if not app.is_admin() then
    raise exception 'only an administrator configures the campaign company'
      using errcode = '42501', hint = 'campaign_admin_required';
  end if;

  -- La société de recette CNDA se reconnaît au numéro d'agrément générique que
  -- seul le cahier de tests CNDA documente. Elle n'a, au sortir du seed, ni
  -- facture ni lot : sans ce contrôle, rien ne l'aurait protégée.
  if v_company.b2_agreement_number = 'TESTCNDA0100' then
    raise exception 'the CNDA test company never carries the GIE campaign profile'
      using errcode = '42501', hint = 'campaign_company_not_dedicated',
            detail = 'Cette société porte le numéro d''agrément générique des tests CNDA : c''est la société de recette CNDA, dont la zone message doit rester « TSF 1.0 - HK INVEST ».';
  end if;

  -- Toute autre société n'est configurable que vide de données métier, ou déjà
  -- marquée comme société de campagne (pour passer de 01996 à 02997).
  if coalesce(v_company.b2_settings ->> 'campagne', '') <> 'VALID-PTV-001 v1.06'
     and (exists (select 1 from public.patients p where p.company_id = v_company.id)
          or exists (select 1 from public.transport_jobs j where j.company_id = v_company.id)
          or exists (select 1 from public.invoices i where i.company_id = v_company.id)
          or exists (select 1 from public.transmission_batches b where b.company_id = v_company.id)) then
    raise exception 'only a dedicated company can carry the GIE campaign profile'
      using errcode = '42501', hint = 'campaign_company_not_dedicated',
            detail = 'Cette société porte déjà des patients, des transports, des factures ou des lots : elle n''est pas une société de campagne.';
  end if;

  select m.* into v_bal from public.gie_vl_mailboxes m where m.bal = p_bal and m.famille = 'AMO';
  if not found then
    raise exception 'unknown AMO mailbox of the Validation front-end: %', p_bal
      using errcode = '22023', hint = 'campaign_mailbox_unknown';
  end if;
  if coalesce(p_ps_number, '') !~ '^[0-9]{9}$' then
    raise exception 'the PS number must be nine digits'
      using errcode = '22023', hint = 'campaign_ps_number_invalid';
  end if;
  if coalesce(p_recipient_type, '') !~ '^[A-Z]{2}$' or coalesce(p_emitter_type, '') !~ '^[A-Z]{2}$' then
    raise exception 'emitter and recipient types are two capital letters'
      using errcode = '22023', hint = 'campaign_type_invalid';
  end if;

  select p.valeur into v_logiciel  from public.gie_campaign_parameters p where p.cle = 'logiciel';
  select p.valeur into v_editeur   from public.gie_campaign_parameters p where p.cle = 'editeur';
  select p.valeur into v_emetteur  from public.gie_campaign_parameters p where p.cle = 'numero_emetteur';
  select p.valeur into v_type_em   from public.gie_campaign_parameters p where p.cle = 'type_emetteur';
  select p.valeur into v_type_dest from public.gie_campaign_parameters p where p.cle = 'type_destinataire';
  select p.valeur into v_ident     from public.gie_campaign_parameters p where p.cle = 'identifiant_logiciel_chiffrement';

  -- Ce que le service Validation a confirmé, et rien d'autre.
  if (v_emetteur  is not null and p_ps_number      is distinct from v_emetteur)
     or (v_type_em   is not null and p_emitter_type   is distinct from v_type_em)
     or (v_type_dest is not null and p_recipient_type is distinct from v_type_dest) then
    raise exception 'the campaign emitter values must be those confirmed by the GIE Validation service'
      using errcode = '22023', hint = 'campaign_value_not_confirmed',
            detail = format('Confirmé par le service Validation : émetteur %s, type émetteur %s, type destinataire %s. Reçu : %s, %s, %s.',
                            v_emetteur, v_type_em, v_type_dest, p_ps_number, p_emitter_type, p_recipient_type);
  end if;

  update public.companies c set
    am_number              = p_ps_number,
    b2_emitter_number      = p_ps_number,
    b2_emitter_type        = p_emitter_type,
    b2_recipient_type      = p_recipient_type,
    -- Le centre du numéro destinataire : « 000 », d'où 00000001000996 et
    -- 00000002000997 au § 3.1.
    b2_centre_informatique = '000',
    -- VALIDATION : certificats de test, profil « IRISTEST/B2 » (ETS-DT-001 § 6.3.2).
    b2_test_mode           = true,
    b2_software_name       = v_logiciel,
    b2_publisher_name      = v_editeur,
    -- ETS-DT-003 [0661] : sans certificat CNDA, les douze premiers caractères
    -- de la raison sociale de l'éditeur. Pas le numéro générique CNDA, qui
    -- n'est documenté que pour les tests CNDA.
    b2_agreement_number    = upper(left(v_editeur, 12)),
    -- L'identifiant de campagne donné par le GIE. En-tête X-SV_CHIFFREMENT.
    gie_encryption_software_id = coalesce(v_ident, c.gie_encryption_software_id),
    b2_settings            = coalesce(c.b2_settings, '{}'::jsonb) || jsonb_build_object(
      'campagne', 'VALID-PTV-001 v1.06',
      'regime', v_bal.regime,
      'caisse', v_bal.caisse,
      'destinataire', split_part(v_bal.bal, '@', 1)),
    updated_at             = now()
  where c.id = v_company.id
  returning * into v_company;

  return v_company;
end
$$;

comment on function public.gie_campaign_configure_company(text, text, text, text) is
  'Donne à la société de l''utilisateur (administrateur) le profil de la campagne VALID-PTV-001 v1.06 : routage vers une BAL AMO du frontal VL, centre 000, mode test, zone message « logiciel - éditeur », identifiant de chiffrement de campagne. N''accepte que l''émetteur et les types confirmés par le service Validation. Refuse la société de recette CNDA (TESTCNDA0100) et toute société qui porte déjà des données métier sans être marquée campagne.';

revoke all on function public.gie_campaign_configure_company(text, text, text, text) from public, anon;
grant execute on function public.gie_campaign_configure_company(text, text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. Les contrôles comparent désormais aux valeurs confirmées.
--
-- Reprise intégrale de la version du 20260914090000 ; seuls changent
-- `identite_emetteur` et `identifiant_chiffrement`.
-- ---------------------------------------------------------------------------
create or replace function public.gie_campaign_checks(
  p_test_code text,
  p_batch_id  uuid default null
)
returns table (controle text, categorie text, ok boolean, detail text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company   public.companies;
  v_test      public.gie_campaign_tests;
  v_zone      text;
  v_attendue  text;
  v_dest      text;
  v_bal       text;
  v_box       public.gie_vl_mailboxes;
  v_sel       record;
  v_imp       record;
  v_file      public.transmission_files;
  v_ligne0    text;
  v_err       integer;
  v_emetteur  text;
  v_type_em   text;
  v_type_dest text;
  v_ident     text;
  v_identite  boolean;
begin
  select c.* into v_company from public.companies c where c.id = app.current_company_id();
  if not found then
    raise exception 'authentication required' using errcode = '28000', hint = 'not_authenticated';
  end if;
  select t.* into v_test from public.gie_campaign_tests t where t.code = p_test_code;
  if not found then
    raise exception 'unknown campaign test: %', p_test_code
      using errcode = '22023', hint = 'campaign_test_unknown';
  end if;

  return query select 'profil_campagne', 'local',
    coalesce(v_company.b2_settings ->> 'campagne', '') = 'VALID-PTV-001 v1.06',
    case when coalesce(v_company.b2_settings ->> 'campagne', '') = 'VALID-PTV-001 v1.06'
      then 'Société de campagne dédiée.'
      else 'La société n''a pas le profil de campagne : gie_campaign_configure_company().' end;

  return query select 'environnement_validation', 'local', v_company.b2_test_mode,
    case when v_company.b2_test_mode then 'Mode test : certificats VALIDATION, profil IRISTEST/B2.'
      else 'La société n''est pas en mode test : ses envois chercheraient des certificats de production.' end;

  if v_test.nature = 'annuaire' then
    return query select 'annuaire_reference', 'local',
      exists (select 1 from public.gie_directory_endpoints e
              where e.environment = 'VALIDATION'
                and e.purpose = case when p_test_code = 'ANNUAIRE_LCR' then 'revocation' else 'certificat' end),
      'DN et attribut lus dans gie_directory_endpoints (VALID-PTV-001 v1.06 § 5.5 / § 5.6).';

    -- Le certificat se juge sur sa signature, la liste de révocation aussi :
    -- elle arrive par un annuaire en clair, et une liste non authentifiée
    -- pourrait avoir perdu un numéro révoqué en chemin.
    return query select 'autorites_installees', 'externe',
      exists (select 1 from public.gie_certificates a
              where a.company_id = v_company.id and a.environment = 'VALIDATION'
                and a.role = 'autorite'),
      case when p_test_code = 'ANNUAIRE_LCR'
        then 'AC FACTURATION-TEST installée au préalable (§ 5.3) : sans elle, la signature de la liste ne peut pas être vérifiée.'
        else 'AC Racine et AC FACTURATION-TEST installées au préalable (§ 5.3) : sans elles, « signé par l''OSI » ne peut pas être vérifié.'
      end;
    return;
  end if;

  -- === Envois ===============================================================
  if v_test.conditionnel then
    return query select 'test_demande', 'externe',
      coalesce((select p.valeur from public.gie_campaign_parameters p
                where p.cle = 'tests_non_chiffres_demandes'), 'non') = 'oui',
      'Les tests non chiffrés du § 6.9.2 ne se passent que si l''interlocuteur Validation les demande.';
  end if;

  v_zone := app.b2_zone_message(v_company);
  select (select p.valeur from public.gie_campaign_parameters p where p.cle = 'logiciel')
         || ' - ' ||
         (select p.valeur from public.gie_campaign_parameters p where p.cle = 'editeur')
    into v_attendue;
  return query select 'zone_message', 'local', v_zone = v_attendue,
    format('Zone message du type 000 (pos. 92-128) : « %s », attendu « %s » (§ 6.4).', v_zone, v_attendue);

  -- Émetteur et types : ceux que le service Validation a confirmés.
  select p.valeur into v_emetteur  from public.gie_campaign_parameters p where p.cle = 'numero_emetteur';
  select p.valeur into v_type_em   from public.gie_campaign_parameters p where p.cle = 'type_emetteur';
  select p.valeur into v_type_dest from public.gie_campaign_parameters p where p.cle = 'type_destinataire';
  v_identite := v_emetteur is not null
    and coalesce(v_company.am_number, '') = v_emetteur
    and coalesce(v_company.b2_emitter_type, '') = coalesce(v_type_em, '')
    and coalesce(v_company.b2_recipient_type, '') = coalesce(v_type_dest, '');
  return query select 'identite_emetteur', 'externe', v_identite,
    case
      when v_emetteur is null then
        format('Numéro émetteur « %s », type destinataire « %s » : à confirmer par l''interlocuteur Validation (§ 6.3.1).',
               coalesce(v_company.am_number, ''), coalesce(v_company.b2_recipient_type, ''))
      when v_identite then
        format('Émetteur %s, type émetteur %s, type destinataire %s : confirmés par le service Validation. Ajout du numéro au frontal VL demandé en parallèle : le premier test dira s''il passe.',
               v_emetteur, v_type_em, v_type_dest)
      else
        format('La société porte l''émetteur « %s », type « %s », type destinataire « %s » ; le service Validation a confirmé %s, %s, %s.',
               coalesce(v_company.am_number, ''), coalesce(v_company.b2_emitter_type, ''),
               coalesce(v_company.b2_recipient_type, ''), v_emetteur, v_type_em, v_type_dest)
    end;

  v_dest := app.b2_company_recipient_number(v_company);
  v_bal  := substring(v_dest from 7 for 2) || substring(v_dest from 12 for 3)
            || '@' || substring(v_dest from 12 for 3) || '.' || substring(v_dest from 7 for 2)
            || '.' || coalesce(nullif(btrim(coalesce(v_company.b2_settings ->> 'domaine_rsv', '')), ''), 'rss.fr');
  select m.* into v_box from public.gie_vl_mailboxes m where m.bal = v_bal and m.famille = 'AMO';
  return query select 'bal_frontal_vl', 'local',
    v_box.bal is not null and (v_test.bal_imposee is null or v_test.bal_imposee = v_bal),
    case
      when v_box.bal is null then format('La BAL « %s » n''est pas une BAL AMO du frontal VL (§ 3.1).', v_bal)
      when v_test.bal_imposee is not null and v_test.bal_imposee <> v_bal then
        format('Le test %s impose %s ; la société route vers %s.', v_test.paragraphe, v_test.bal_imposee, v_bal)
      else format('BAL %s, numéro destinataire %s.', v_bal, v_box.numero_destinataire)
    end;

  -- La garde `encryption_id_unassigned` refuse tout envoi réel sans lui. En
  -- campagne, il doit être celui que le GIE a donné.
  select p.valeur into v_ident from public.gie_campaign_parameters p where p.cle = 'identifiant_logiciel_chiffrement';
  return query select 'identifiant_chiffrement', 'externe',
    coalesce(v_company.gie_encryption_software_id, '') <> ''
      and (v_ident is null or v_company.gie_encryption_software_id = v_ident),
    case
      when coalesce(v_company.gie_encryption_software_id, '') = '' then
        'Identifiant du logiciel de chiffrement non attribué : ETS-DT-001 § 6.3.1.1, étape 5, avant les tests.'
      when v_ident is not null and v_company.gie_encryption_software_id <> v_ident then
        format('La société porte l''identifiant « %s » ; celui de la campagne, donné par le GIE, est « %s ».',
               v_company.gie_encryption_software_id, v_ident)
      else
        format('Identifiant du logiciel de chiffrement : %s (en-tête X-SV_CHIFFREMENT)%s.',
               v_company.gie_encryption_software_id,
               case when v_ident is not null then ', donné par le GIE pour la campagne de validation' else '' end)
    end;

  if v_test.chiffrement then
    return query select 'annuaire_passe', 'externe',
      exists (select 1 from public.gie_campaign_runs r
              where r.company_id = v_company.id and r.test_code = 'ANNUAIRE_CERTIFICAT'
                and r.annuaire_conforme and r.annuaire_dn ilike 'cn=' || v_bal || ',%')
      and exists (select 1 from public.gie_campaign_runs r
                  where r.company_id = v_company.id and r.test_code = 'ANNUAIRE_LCR' and r.annuaire_conforme),
      format('Tests 5.5 (certificat de %s) et 5.6 (liste de révocation) passés : « avant de procéder à un chiffrement, le système doit avoir téléchargé… » (§ 5.1).', v_bal);

    select * into v_sel from app.certificat_chiffrement_actif(v_bal);
    if v_test.certificat_revoque then
      select * into v_imp from public.gie_campaign_certificat_impose(p_test_code, v_bal);
      return query select 'certificat_revoque_impose', 'externe', v_imp.retenu, v_imp.motif;
      return query select 'certificat_de_renvoi', 'externe', coalesce(v_sel.retenu, false),
        'Certificat valide pour le renvoi après le 4000 : ' || coalesce(v_sel.motif, '');
    else
      return query select 'certificat', 'externe', coalesce(v_sel.retenu, false), coalesce(v_sel.motif, '');
    end if;
  end if;

  -- === Le lot, quand on en désigne un =======================================
  if p_batch_id is not null then
    select count(*) into v_err from public.b2_file_preflight(p_batch_id) p where p.severity = 'error';
    return query select 'lot_controle', 'local', v_err = 0,
      format('%s anomalie(s) bloquante(s) au contrôle avant envoi.', v_err);

    select f.* into v_file from public.transmission_files f
    where f.batch_id = p_batch_id and f.company_id = v_company.id
    limit 1;
    v_ligne0 := split_part(coalesce(v_file.content, ''), E'\n', 1);

    return query select 'fichier_zone_message', 'local',
      btrim(substring(v_ligne0 from 92 for 37)) = v_attendue,
      format('Le fichier porte « %s » en positions 92-128.', btrim(substring(v_ligne0 from 92 for 37)));

    -- Le fichier est figé à sa production ; l'adresse, elle, se compose à
    -- l'envoi. Si le routage de la société a changé entre-temps, les deux ne
    -- désignent plus la même caisse, et le frontal rejetterait le fichier.
    return query select 'fichier_destinataire', 'local',
      v_box.bal is not null and substring(v_ligne0 from 28 for 14) = v_box.numero_destinataire,
      format('Numéro destinataire du fichier « %s », attendu par %s : « %s ».',
             substring(v_ligne0 from 28 for 14), coalesce(v_box.bal, v_bal), coalesce(v_box.numero_destinataire, '—'));
  end if;
end
$$;

comment on function public.gie_campaign_checks(text, uuid) is
  'Les contrôles d''un test de la campagne, avec leur catégorie : « local » ne dépend que de TSF, « externe » attend le GIE, Validation ou le réseau. L''émetteur, les types et l''identifiant de chiffrement se comparent aux valeurs confirmées par le service Validation. Avec un lot, contrôle aussi le fichier figé contre la BAL.';

revoke all on function public.gie_campaign_checks(text, uuid) from public, anon;
grant execute on function public.gie_campaign_checks(text, uuid) to authenticated, service_role;
