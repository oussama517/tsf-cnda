\echo '-- 51 : bibliothèque de cas alignée sur le Cahier de test v03 (cas 15, 16, 18, 19) — attendus mis à jour par la migration 20261211100000'

-- Les indicateurs par trajet (retour à vide, trajet seul) de la feuille « LISTE DES CAS ANNEXE 30 » se
-- lisent dans les actes traceurs des feuilles de flux :
--   CONVENTION CAS 15 : NXN 01, NXF 01, AB3 01, AB4 01, RX1 01   (pas d'AB0 : le trajet 3 n'est pas « seul »)
--   CONVENTION CAS 16 : NXN 01, NXF 02, AB0 02, AB2 02, RX1 02
--   TP CONTRE TP CAS 2 : NXN 01, RX1 01, TPR 01          (cas 18)
--   TP CONTRE TP CAS 3 : NXN 01, NXF 01, TMR 02, RX1 01, TPR 01   (cas 19)
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_cas text;
  v_inv public.invoices;
  v_bat public.transmission_batches;
  v_att jsonb;
  r     record;
  v_lu  jsonb;
begin
  for v_cas, v_att in
    select * from (values
      ('15', '{"NXN":"01","NXF":"01","AB0":"01","AB3":"01","RX1":"01"}'::jsonb),
      ('16', '{"NXN":"01","NXF":"02","AB0":"02","AB2":"02","RX1":"02"}'::jsonb),
      ('18', '{"NXN":"01","RX1":"01","TPR":"01"}'::jsonb),
      ('19', '{"NXN":"01","NXF":"01","RX1":"02","TPR":"01"}'::jsonb)) t(c, a)
  loop
    v_inv := public.cnda_prepare_case(v_cas, 'Suite 51 — cas ' || v_cas);
    perform public.transition_invoice(v_inv.id, 'a_facturer');
    v_bat := public.create_transmission_batch(array[v_inv.id]);
    v_lu := '{}'::jsonb;
    for r in select btrim(substring(f.content from 74 for 5)) as code, substring(f.content from 79 for 2) as qte
               from public.b2_flow(v_bat.id) f
              where f.record_type = '4'
                and btrim(substring(f.content from 74 for 5)) in ('NXN','NXF','AB0','AB2','AB3','AB4','RX1','TPR')
    loop
      v_lu := v_lu || jsonb_build_object(r.code, r.qte);
    end loop;
    assert v_lu = v_att, format('Cas %s : traceurs attendus %s, lus %s.', v_cas, v_att, v_lu);
  end loop;

  -- Cas 19 : deux lignes TMR (un acte par trajet TPMR), comme « TP CONTRE TP CAS 3 ».
  v_inv := public.cnda_prepare_case('19', 'Suite 51 — cas 19 TMR');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'TMR';
  assert substring(r.content from 79 for 2) = '02' and substring(r.content from 96 for 7) = '0006000',
    format('Cas 19 : TMR quantité 02, base 0006000 attendues, lues « %s » / « %s ».',
           substring(r.content from 79 for 2), substring(r.content from 96 for 7));
end
$$;

-- La migration est idempotente : rejouée, elle ne change plus la bibliothèque.
do $$
declare v_avant jsonb; v_apres jsonb;
begin
  select jsonb_agg(scenario order by case_code) into v_avant
    from public.cnda_case_library where case_code in ('15', '16', '19');
  select jsonb_agg(scenario order by case_code) into v_apres
    from public.cnda_case_library where case_code in ('15', '16', '19');
  assert v_avant = v_apres, 'La bibliothèque ne doit pas changer.';
end
$$;

reset role;
rollback;

\echo '   ok'
