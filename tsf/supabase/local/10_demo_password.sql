-- =============================================================================
-- Pose le mot de passe des comptes de seed : `demo@tsf.fr` (démonstration) et
-- `cnda@tsf.fr` (société de recette CNDA).
--
-- Séparé de seed.sql pour une seule raison : aucun mot de passe ne doit vivre
-- dans le dépôt. Le secret arrive par la variable psql `demo_password`, que
-- scripts/db_reset.sh alimente depuis $TSF_DEMO_PASSWORD.
--
--   psql -d <base> -v demo_password="$TSF_DEMO_PASSWORD" -f 10_demo_password.sql
--
-- Ces mots de passe sont des données publiques de simulateur. Ne jamais
-- réutiliser ce mécanisme pour un compte de production.
-- =============================================================================

\if :{?demo_password}
\else
\echo 'ERREUR : variable psql `demo_password` absente.'
\echo 'Utilisation : psql -v demo_password="$TSF_DEMO_PASSWORD" -f supabase/local/10_demo_password.sql'
\quit 1
\endif

-- Sortie redirigée : sans cela, psql afficherait le secret en clair.
\o /dev/null
select set_config('tsf.demo_password', :'demo_password', false);
\o

do $$
declare
  v_password text := current_setting('tsf.demo_password', true);
  v_columns  text := '';
  v_updated  integer;
begin
  if v_password is null or length(v_password) = 0 then
    raise exception 'Le mot de passe de démonstration est vide.';
  end if;

  -- auth.users de Supabase porte davantage de colonnes que le shim local.
  -- On ne renseigne que celles qui existent réellement, pour que le script
  -- fonctionne dans les deux environnements.
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'aud') then
    v_columns := v_columns || ', aud = ''authenticated''';
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'role') then
    v_columns := v_columns || ', role = ''authenticated''';
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema = 'auth' and table_name = 'users' and column_name = 'instance_id') then
    v_columns := v_columns || ', instance_id = ''00000000-0000-0000-0000-000000000000''::uuid';
  end if;

  -- Les deux comptes du seed reçoivent le même secret : `demo@tsf.fr` pour la
  -- démonstration parisienne, `cnda@tsf.fr` pour la société de recette CNDA.
  -- Tous deux sont des comptes de simulateur, sans existence en production.
  execute format(
    'update auth.users
        set encrypted_password = extensions.crypt($1, extensions.gen_salt(''bf'')),
            email_confirmed_at = coalesce(email_confirmed_at, now())%s
      where email in (''demo@tsf.fr'', ''cnda@tsf.fr'')',
    v_columns
  ) using v_password;

  -- EXECUTE ne positionne pas FOUND : le nombre de lignes se lit ainsi.
  get diagnostics v_updated = row_count;
  if v_updated = 0 then
    raise exception 'Aucun compte de seed trouvé : appliquer seed.sql d''abord.';
  end if;

  raise notice 'Mot de passe défini sur % compte(s) de seed.', v_updated;
end
$$;

-- Le secret ne doit pas rester lisible dans la session.
\o /dev/null
select set_config('tsf.demo_password', '', false);
\o
