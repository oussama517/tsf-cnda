\echo '-- 02 : inscription atomique, doublons e-mail et SIRET'

-- --- Doublon d'e-mail : refusé par auth.users, avant même le métier ----------
do $$
begin
  assert test.raises(
    $q$insert into auth.users (id, email) values (gen_random_uuid(), 'demo@tsf.fr')$q$
  ), 'Un second compte a pu être créé avec une adresse e-mail déjà utilisée.';
end
$$;

begin;

-- Utilisateur Auth fraîchement inscrit, sans profil : l'état exact dans lequel
-- l'application se trouve entre signUp() et complete_registration().
insert into auth.users (id, email, email_confirmed_at, created_at, updated_at)
values ('22000000-0000-0000-0000-000000000001', 'nouveau@tsf.fr', now(), now(), now()),
       ('22000000-0000-0000-0000-000000000002', 'autre@tsf.fr',   now(), now(), now());

set local role authenticated;
do $login$ begin perform test.login('22000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_company uuid;
  v_again   uuid;
begin
  -- Le SIRET arrive formaté comme le saisit l'utilisateur : il est normalisé.
  v_company := public.complete_registration(
    'Taxi Santé Nora', '987 654 321 00019', '8 avenue de France', '75013', 'Paris',
    'Nora', 'Petit', '06 44 55 66 77', 'nora',
    array['taxi', 'vsl']::public.activity_type[]
  );
  assert v_company is not null, 'Aucune société créée.';

  assert (select siret from public.companies where id = v_company) = '98765432100019',
    'Le SIRET n''a pas été normalisé.';
  assert (select role from public.profiles where id = '22000000-0000-0000-0000-000000000001') = 'admin',
    'Le créateur de la société doit être administrateur.';
  assert (select count(*) from public.company_activities where company_id = v_company) = 2,
    'Les activités n''ont pas toutes été enregistrées.';

  -- Idempotence : rejouer après un échec réseau ne doit rien dupliquer.
  v_again := public.complete_registration(
    'Autre nom ignoré', '11111111100011', 'x', '75001', 'Paris', 'Nora', 'Petit',
    '', 'nora', array['taxi']::public.activity_type[]
  );
  assert v_again = v_company, 'Un second appel a créé une nouvelle société.';
  assert (select count(*) from public.companies where siret = '11111111100011') = 0,
    'Un second appel a créé une société parasite.';
end
$$;

-- --- Doublon de SIRET : un autre utilisateur, le même SIRET ------------------
do $login$ begin perform test.login('22000000-0000-0000-0000-000000000002'); end $login$;

do $$
begin
  assert test.raises(
    $q$select public.complete_registration(
         'Concurrent', '98765432100019', '1 rue X', '75001', 'Paris',
         'Paul', 'Simon', '', null, array['taxi']::public.activity_type[])$q$,
    'duplicate_siret'
  ), 'Un SIRET déjà enregistré a été accepté.';

  -- Et l'échec métier n'a laissé aucune trace : rien n'est créé à moitié.
  assert (select count(*) from public.profiles
          where id = '22000000-0000-0000-0000-000000000002') = 0,
    'Un profil orphelin subsiste après un échec d''inscription.';

  -- Validation : SIRET trop court, code postal invalide, activités vides.
  assert test.raises(
    $q$select public.complete_registration('X', '123', 'r', '75001', 'P', 'A', 'B',
         '', null, array['taxi']::public.activity_type[])$q$, 'invalid_siret'
  ), 'Un SIRET de 3 chiffres a été accepté.';
  assert test.raises(
    $q$select public.complete_registration('X', '98765432100020', 'r', '7', 'P', 'A', 'B',
         '', null, array['taxi']::public.activity_type[])$q$, 'invalid_postal_code'
  ), 'Un code postal invalide a été accepté.';
  assert test.raises(
    $q$select public.complete_registration('X', '98765432100020', 'r', '75001', 'P', 'A', 'B',
         '', null, array[]::public.activity_type[])$q$, 'missing_activities'
  ), 'Une inscription sans activité a été acceptée.';
end
$$;

reset role;
rollback;
\echo '   ok'
