-- =============================================================================
-- Outillage de test.
-- Volontairement minimal : pas de pgTAP, indisponible sur la machine et absent
-- de l'image Supabase par défaut. Les assertions utilisent ASSERT de PL/pgSQL,
-- qui interrompt le script sur échec — combiné à ON_ERROR_STOP, un test qui
-- échoue fait échouer le lanceur.
-- =============================================================================

create schema if not exists test;
grant usage on schema test to public;

-- Simule la session PostgREST d'un utilisateur : renseigne exactement le
-- paramètre que lit auth.uid(). `is_local` = true : l'effet disparaît à la fin
-- de la transaction, un test ne peut donc pas contaminer le suivant.
create or replace function test.login(p_user uuid)
returns void
language plpgsql
as $$
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text,
    true
  );
end
$$;

create or replace function test.logout()
returns void
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims', '', true);
end
$$;

-- Exécute `p_sql` et indique si une exception a été levée. Si `p_hint` est
-- fourni, l'exception doit porter exactement ce HINT : on vérifie ainsi la
-- cause précise, et non le simple fait qu'« une erreur » soit survenue.
create or replace function test.raises(p_sql text, p_hint text default null)
returns boolean
language plpgsql
as $$
declare
  v_hint text;
begin
  execute p_sql;
  return false;
exception
  when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if p_hint is null then
      return true;
    end if;
    return v_hint is not distinct from p_hint;
end
$$;

grant execute on function test.login(uuid)          to public;
grant execute on function test.logout()             to public;
grant execute on function test.raises(text, text)   to public;
