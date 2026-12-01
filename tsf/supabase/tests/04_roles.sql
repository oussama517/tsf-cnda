\echo '-- 04 : séparation des rôles (un chauffeur ne touche pas aux options admin)'

begin;
set local role authenticated;
-- Marc Leroy, chauffeur de la société A.
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000002'); end $login$;

do $$
declare
  v_rows integer;
begin
  -- Il voit bien les données métier de sa société : le rôle restreint les
  -- réglages, pas le travail quotidien.
  -- Ce que ce test éprouve, c'est la VISIBILITÉ sous RLS, pas un inventaire.
  --
  -- La pile locale est partagée avec les tests d'intégration iOS, qui créent
  -- puis retirent des transports : un total figé y devient faux dès qu'une
  -- exécution est interrompue avant son nettoyage, et l'échec accuse alors la
  -- RLS d'un défaut qui n'est pas le sien. On vérifie donc que le chauffeur
  -- voit bien le jeu documenté, transport nommément désigné compris.
  assert (select count(*) from public.transport_jobs) >= 16,
    'Le chauffeur ne voit pas tous les transports de sa société.';
  assert exists (
    select 1 from public.transport_jobs j
    where j.id = '50000000-0000-0000-0000-000000000001'
  ), 'Le chauffeur ne voit pas le transport de référence de sa société.';

  -- Paramètres de structure : lecture autorisée, écriture refusée.
  assert (select count(*) from public.companies) = 1,
    'Le chauffeur doit pouvoir lire la fiche de sa société.';
  update public.companies set name = 'Renommée par un chauffeur'
   where id = '10000000-0000-0000-0000-000000000001';
  get diagnostics v_rows = row_count;
  assert v_rows = 0, 'Un chauffeur a pu renommer la société.';

  assert test.raises(
    $q$insert into public.company_activities (company_id, activity)
       values ('10000000-0000-0000-0000-000000000001', 'vsl')$q$
  ), 'Un chauffeur a pu ajouter une activité à la structure.';

  delete from public.company_activities
   where company_id = '10000000-0000-0000-0000-000000000001' and activity = 'taxi';
  get diagnostics v_rows = row_count;
  assert v_rows = 0, 'Un chauffeur a pu retirer une activité de la structure.';

  -- Auto-promotion : refusée par le trigger de garde.
  assert test.raises(
    $q$update public.profiles set role = 'admin'
        where id = '20000000-0000-0000-0000-000000000002'$q$,
    'role_change_forbidden'
  ), 'Un chauffeur a pu se promouvoir administrateur.';

  -- Il peut en revanche corriger ses propres coordonnées.
  update public.profiles set phone = '06 00 00 00 00'
   where id = '20000000-0000-0000-0000-000000000002';
  get diagnostics v_rows = row_count;
  assert v_rows = 1, 'Un chauffeur ne peut pas mettre à jour ses coordonnées.';

  -- Mais pas celles d'un collègue.
  update public.profiles set phone = '06 00 00 00 00'
   where id = '20000000-0000-0000-0000-000000000001';
  get diagnostics v_rows = row_count;
  assert v_rows = 0, 'Un chauffeur a pu modifier le profil d''un collègue.';
end
$$;

-- L'administrateur de la même société, lui, peut tout cela.
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_rows integer;
begin
  update public.companies set name = 'TSF Mobilité Santé'
   where id = '10000000-0000-0000-0000-000000000001';
  get diagnostics v_rows = row_count;
  assert v_rows = 1, 'Un administrateur ne peut pas modifier sa société.';

  update public.profiles set role = 'manager'
   where id = '20000000-0000-0000-0000-000000000002';
  get diagnostics v_rows = row_count;
  assert v_rows = 1, 'Un administrateur ne peut pas changer le rôle d''un membre.';

  -- Le rattachement à une société reste immuable, même pour un administrateur :
  -- c'est ce qui empêche de se déplacer vers une autre société.
  assert test.raises(
    $q$update public.profiles
          set company_id = '11000000-0000-0000-0000-000000000002'
        where id = '20000000-0000-0000-0000-000000000002'$q$,
    'company_change_forbidden'
  ), 'Un administrateur a pu rattacher un membre à une autre société.';
end
$$;

reset role;
rollback;
\echo '   ok'
