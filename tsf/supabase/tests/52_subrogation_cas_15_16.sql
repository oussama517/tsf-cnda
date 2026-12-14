\echo '-- 52 : subrogation posée par la bibliothèque sur les cas 15 et 16 seulement (CR du 14/12/2026)'
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_cas text;
  v_inv public.invoices;
  v_attendu boolean;
begin
  for v_cas, v_attendu in
    select * from (values ('15', true), ('16', true), ('19', false), ('22', false), ('23', false)) t(c, a)
  loop
    v_inv := public.cnda_prepare_case(v_cas, 'Suite 52 — cas ' || v_cas);
    assert v_inv.subrogation = v_attendu,
      format('Cas %s : subrogation attendue %s, lue %s.', v_cas, v_attendu, v_inv.subrogation);
  end loop;
end
$$;

reset role;
rollback;

\echo '   ok'
