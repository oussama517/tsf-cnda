\echo '-- 09 : référentiels B2 (assurés, prescripteurs, conducteurs, véhicules, barème)'

-- ---------------------------------------------------------------------------
-- Isolation multi-société sur les tables nouvelles.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;  -- admin société B

do $$
declare
  v_seen integer;
begin
  -- Le référentiel de la société A est invisible depuis la société B.
  select count(*) into v_seen from public.drivers;
  assert v_seen = 0, format('La société B voit %s conducteur(s) de la société A.', v_seen);

  select count(*) into v_seen from public.vehicles;
  assert v_seen = 0, format('La société B voit %s véhicule(s) de la société A.', v_seen);

  select count(*) into v_seen from public.insureds;
  assert v_seen = 0, 'La société B voit les assurés de la société A.';

  select count(*) into v_seen from public.prescribers;
  assert v_seen = 0, 'La société B voit les prescripteurs de la société A.';

  select count(*) into v_seen from public.company_tariffs;
  assert v_seen = 0, 'La société B voit le barème de la société A.';

  select count(*) into v_seen from public.invoice_lines;
  assert v_seen = 0, 'La société B voit les lignes de facturation de la société A.';

  select count(*) into v_seen from public.b2_invoice_snapshots;
  assert v_seen = 0, 'La société B voit les instantanés de la société A.';

  -- Écrire chez le voisin est refusé par la policy WITH CHECK.
  assert test.raises($q$
    insert into public.drivers (company_id, first_name, last_name)
    values ('10000000-0000-0000-0000-000000000001', 'Intrus', 'Malveillant')
  $q$), 'La société B a pu créer un conducteur chez la société A.';

  -- La clé étrangère COMPOSITE interdit d'emprunter l'assuré d'une autre
  -- société, même en restant dans sa propre ligne.
  assert test.raises($q$
    update public.patients
       set insured_id = 'a3000000-0000-0000-0000-000000000001'
     where id = '31000000-0000-0000-0000-000000000001'
  $q$), 'Un patient de la société B a pu référencer un assuré de la société A.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- NIR : forme contrôlée, unicité par société, et rien en clair dans l'erreur.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_message text;
begin
  assert test.raises($q$
    insert into public.insureds (company_id, first_name, last_name, nir)
    values ('10000000-0000-0000-0000-000000000001', 'Test', 'Format', '12345')
  $q$, 'invalid_nir'), 'Un NIR trop court a été accepté.';

  assert test.raises($q$
    insert into public.insureds (company_id, first_name, last_name, nir)
    values ('10000000-0000-0000-0000-000000000001', 'Test', 'Format', 'AAAAAAAAAAAAAAA')
  $q$, 'invalid_nir'), 'Un NIR non numérique a été accepté.';

  -- Le message d'erreur ne doit contenir aucune valeur : c'est ce qui permet de
  -- le journaliser sans violer l'interdiction de tracer un NIR.
  begin
    insert into public.insureds (company_id, first_name, last_name, nir)
    values ('10000000-0000-0000-0000-000000000001', 'Test', 'Fuite', '199999900000099X');
    assert false, 'Un NIR invalide a été accepté.';
  exception
    when others then
      get stacked diagnostics v_message = message_text;
      assert v_message not like '%199999900000099%',
        'Le message d''erreur recopie le NIR fourni.';
  end;

  -- Unicité par société : l'index porte sur l'empreinte, pas sur le numéro.
  assert test.raises($q$
    insert into public.insureds (company_id, first_name, last_name, nir)
    values ('10000000-0000-0000-0000-000000000001', 'Doublon', 'Assure', '199999900000024')
  $q$), 'Un NIR d''assuré a pu être dupliqué dans la même société.';

  -- Le formulaire sépare le numéro (13 caractères) de sa clé (2 chiffres). Les
  -- fiches du prototype ne portent que le numéro : les refuser rendrait
  -- inexploitable tout dossier déjà saisi.
  insert into public.insureds (company_id, first_name, last_name, nir)
  values ('10000000-0000-0000-0000-000000000001', 'Test', 'Sans clé', '1800175123456');
  assert (select nir from public.insureds where last_name = 'Sans clé') = '1800175123456',
    'Un NIR de 13 caractères, sans clé, a été refusé ou altéré.';

  -- Quand la clé est fournie, elle est vérifiée. C'est le seul contrôle qui
  -- rattrape une faute de frappe avant le rejet NOEMIE.
  assert app.nir_control_key('1800175123456') = 60,
    'La clé de contrôle calculée est incorrecte.';

  -- Saisi comme sur le formulaire, séparateurs compris : normalisé, pas rejeté.
  insert into public.insureds (company_id, first_name, last_name, nir)
  values ('10000000-0000-0000-0000-000000000001', 'Test', 'Avec clé', '1 80 01 75 123 456 60');
  assert (select nir from public.insureds where last_name = 'Avec clé') = '180017512345660',
    'Un NIR complet, saisi avec ses séparateurs, a été refusé ou mal normalisé.';

  assert test.raises($q$
    insert into public.insureds (company_id, first_name, last_name, nir)
    values ('10000000-0000-0000-0000-000000000001', 'Test', 'Clé fausse', '180017512345661')
  $q$, 'invalid_nir_key'), 'Un NIR à clé fausse a été accepté.';

  -- La Corse s'écrit 2A ou 2B : la substitution officielle doit être appliquée,
  -- sans quoi tout assuré corse serait refusé.
  assert app.nir_control_key('180012A123456') = 47,
    'La clé de contrôle corse ne suit pas la substitution officielle.';
  insert into public.insureds (company_id, first_name, last_name, nir)
  values ('10000000-0000-0000-0000-000000000001', 'Test', 'Corse', '180012A12345647');
  assert (select nir from public.insureds where last_name = 'Corse') = '180012A12345647',
    'Un NIR corse valide a été refusé.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Barème : versionné, sans chevauchement, écriture réservée aux admins.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  v_start   date := date_trunc('year', (now() at time zone 'Europe/Paris'))::date;
  v_amount  integer;
begin
  -- Le barème en vigueur est celui du seed.
  assert public.effective_tariff('fx', v_start) = 2400,
    'Le forfait en vigueur ne correspond pas au barème du seed.';
  assert public.effective_tariff('fx', v_start - 1) is null,
    'Un barème s''applique avant sa date d''effet.';

  -- Deux barèmes concurrents pour un même code sont refusés par le moteur.
  assert test.raises(format($q$
    insert into public.company_tariffs (company_id, code, amount_cents, effective_from)
    values ('%s', 'fx', 9999, '%s')
  $q$, c_company, v_start + 10)),
    'Deux barèmes se chevauchent pour un même code.';

  -- Un avenant qui ferme le précédent est accepté, et prend le relais.
  update public.company_tariffs
     set effective_to = v_start + 180
   where company_id = c_company and code = 'fx';

  insert into public.company_tariffs (company_id, code, amount_cents, effective_from)
  values (c_company, 'fx', 2600, v_start + 180);

  v_amount := public.effective_tariff('fx', v_start + 179);
  assert v_amount = 2400, format('Avant l''avenant, le forfait devrait valoir 2400, obtenu %s.', v_amount);
  v_amount := public.effective_tariff('fx', v_start + 180);
  assert v_amount = 2600, format('Après l''avenant, le forfait devrait valoir 2600, obtenu %s.', v_amount);

  -- Une période fermée avant son ouverture n'a pas de sens.
  assert test.raises(format($q$
    insert into public.company_tariffs (company_id, code, amount_cents, effective_from, effective_to)
    values ('%s', 'tmr', 100, '%s', '%s')
  $q$, c_company, v_start + 10, v_start)),
    'Un barème a pu se terminer avant de commencer.';
end
$$;

reset role;
rollback;

-- Un chauffeur ne modifie pas le barème conventionnel.
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000002'); end $login$;  -- rôle driver

do $$
declare
  v_touched integer;
begin
  assert (select count(*) from public.company_tariffs) = 5,
    'Le chauffeur devrait pouvoir consulter le barème de sa société.';

  assert test.raises($q$
    insert into public.company_tariffs (company_id, code, amount_cents, effective_from)
    values ('10000000-0000-0000-0000-000000000001', 'pea', 1, date '2000-01-01')
  $q$), 'Un chauffeur a pu créer un tarif conventionnel.';

  -- Une policy UPDATE ne lève pas d'erreur : elle rend simplement la ligne
  -- inatteignable. L'assertion porte donc sur le nombre de lignes touchées,
  -- pas sur une exception — un test qui attendrait une erreur passerait ici
  -- pour la mauvaise raison.
  update public.company_tariffs set amount_cents = 1 where code = 'fx';
  get diagnostics v_touched = row_count;
  assert v_touched = 0,
    format('Un chauffeur a modifié %s ligne(s) du barème conventionnel.', v_touched);
  assert public.effective_tariff('fx') = 2400,
    'Le barème a changé alors que le chauffeur n''y a pas droit.';

  delete from public.company_tariffs where code = 'pea';
  get diagnostics v_touched = row_count;
  assert v_touched = 0,
    format('Un chauffeur a supprimé %s ligne(s) du barème conventionnel.', v_touched);

  -- En revanche il enregistre bien un véhicule : c'est de l'exploitation.
  insert into public.vehicles (company_id, registration, ads_number)
  values ('10000000-0000-0000-0000-000000000001', 'ZZ-999-ZZ', '7500999');
  assert true;
end
$$;

reset role;
rollback;
\echo '   ok'
