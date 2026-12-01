\echo '-- 48 : taux 055 (maladie) et schéma C2S de l''Annexe 30 — motif 0601'

-- Annexe 30 (CNAM, 26/09/2025) : « CONVENTION CAS 1, 5, 6, 7, 10 » portent le taux
-- 055 sur FX1, KXN, SX1, PEA, TMR ; « CONVENTION CAS 15 » (C2S, TP AMO & AMC)
-- porte le même taux 055, la part AMC (122-128) étant dépense - AMO (le cas 19 est un cas AME).
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_cas text;
  v_inv public.invoices;
  v_bat public.transmission_batches;
  r     record;
  n     int;
begin
  foreach v_cas in array array['01', '05', '08', '10', '23', '15', '15 Bis', '21', '22', '16'] loop
    v_inv := public.cnda_prepare_case(v_cas, 'Suite 48 — cas ' || v_cas);
    perform public.transition_invoice(v_inv.id, 'a_facturer');
    v_bat := public.create_transmission_batch(array[v_inv.id]);
    n := 0;

    for r in
      select f.content from public.b2_flow(v_bat.id) f
       where f.record_type in ('4', '4A')
         and trim(substring(f.content from 74 for 5)) in ('FX1', 'FX2', 'KXN', 'SX1', 'PEA', 'TMR')
    loop
      n := n + 1;
      if v_cas in ('15', '15 Bis', '21', '22') then
        assert substring(r.content from 103 for 3) = '055'
           and substring(r.content from 106 for 7)::bigint
             = round(substring(r.content from 96 for 7)::bigint * 0.55)
           and substring(r.content from 96 for 7) = substring(r.content from 113 for 7),
          format('Cas %s C2S : taux 055, AMO = 55 %% de la base : « %s ».', v_cas, substring(r.content from 74 for 55));
        assert substring(r.content from 120 for 1) = ' '
           and substring(r.content from 122 for 7)::bigint
             = substring(r.content from 113 for 7)::bigint - substring(r.content from 106 for 7)::bigint,
          format('Cas %s C2S : part AMC = dépense - AMO : « %s ».', v_cas, substring(r.content from 74 for 55));
      elsif v_cas = '16' then
        assert substring(r.content from 103 for 3) = '100'
           and substring(r.content from 106 for 7) = substring(r.content from 113 for 7),
          format('Cas 16 : taux 100 et AMO = dépense attendus : « %s ».', substring(r.content from 74 for 55));
      else
        assert substring(r.content from 103 for 3) = '055',
          format('Cas %s : taux 055 attendu (Annexe 30), obtenu « %s ».', v_cas, substring(r.content from 103 for 3));
        assert substring(r.content from 106 for 7)::bigint
             = round(substring(r.content from 96 for 7)::bigint * 0.55),
          format('Cas %s : AMO = 55 %% de la base, obtenu « %s ».', v_cas, substring(r.content from 74 for 55));
        assert substring(r.content from 122 for 7) = '0000000' and substring(r.content from 120 for 1) = ' ',
          format('Cas %s : pas de part AMC en AMO seul.', v_cas);
      end if;
    end loop;
    assert n > 0, format('Cas %s : aucune ligne tarifante.', v_cas);
  end loop;

  -- Type 5 du C2S : participation assuré avant AMC (82-89) = total facturé - AMO.
  v_inv := public.cnda_prepare_case('15', 'Suite 48 — type 5 C2S');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f where f.record_type = '5';
  assert substring(r.content from 58 for 8)::bigint
       = substring(r.content from 66 for 8)::bigint + substring(r.content from 74 for 8)::bigint
     and substring(r.content from 74 for 8) = substring(r.content from 82 for 8),
    format('Type 5 C2S : total = AMO + participation, participation = AMC : « %s ».', substring(r.content from 58 for 32));

  -- La référence exacte de l'Annexe 30, cas 1 : FX1 13,00 € -> AMO 7,15 €.
  v_inv := public.cnda_prepare_case('01', 'Suite 48 — référence Annexe 30');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4A' and trim(substring(f.content from 74 for 5)) = 'FX1';
  assert substring(r.content from 96 for 7) = '0001300'
     and substring(r.content from 103 for 3) = '055'
     and substring(r.content from 106 for 7) = '0000715'
     and substring(r.content from 113 for 7) = '0001300',
    format('Cas 01 : FX1 attendu 0001300 / 055 / 0000715 / 0001300, obtenu « %s ».', substring(r.content from 96 for 24));
end
$$;

reset role;
rollback;

\echo '   ok'
