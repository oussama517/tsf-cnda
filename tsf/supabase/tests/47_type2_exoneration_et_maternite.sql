\echo '-- 47 : type 2 — justification d''exonération et date de maternité'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Norme B2 juin 2007, type 2 : la position 79 est obligatoire, « 0 » y dit
-- « pas d'exonération » ; pour la maternité (30), elle est toujours à zéro ;
-- les positions 80-85 portent la date de maternité, obligatoire en nature 30.
-- Les fichiers de recette produits le 18/09/2026 portaient la position 79 à
-- blanc, et le cas 16 serait parti sans date de maternité.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_cas  text;
  v_inv  public.invoices;
  v_bat  public.transmission_batches;
  v_t2   text;
begin
  foreach v_cas in array array['03', '16'] loop
    v_inv := public.cnda_prepare_case(v_cas, 'Suite 47 — cas ' || v_cas);
    perform public.transition_invoice(v_inv.id, 'a_facturer');
    v_bat := public.create_transmission_batch(array[v_inv.id]);
    select f.content into v_t2 from public.b2_flow(v_bat.id) f where f.record_type = '2';

    assert substring(v_t2 from 79 for 1) = '0',
      format('Cas %s : justification d''exonération « %s » en position 79, attendu « 0 ».',
             v_cas, substring(v_t2 from 79 for 1));

    if v_cas = '16' then
      assert substring(v_t2 from 77 for 2) = '30',
        format('Cas 16 : nature d''assurance « %s », attendu 30 (maternité).', substring(v_t2 from 77 for 2));
      assert substring(v_t2 from 80 for 6) = '250201',
        format('Cas 16 : date de maternité « %s » en positions 80-85, attendu 250201 (DPG du 01/02/2025).',
               substring(v_t2 from 80 for 6));
    else
      -- Zone numérique absente : à zéro, comme la date d'accident voisine.
      assert substring(v_t2 from 77 for 2) = '10' and substring(v_t2 from 80 for 6) = '000000',
        format('Cas 03 : nature 10 et aucune date de maternité attendues — « %s ».', substring(v_t2 from 77 for 9));
    end if;
  end loop;
end
$$;

-- Une exonération renseignée sur la prescription est transmise telle quelle.
do $$
declare
  v_inv public.invoices;
  v_bat public.transmission_batches;
  v_t2  text;
begin
  v_inv := public.cnda_prepare_case('04', 'Suite 47 — exonération ALD');
  update public.prescriptions set exemption_code = '4'
   where transport_job_id = any (app.invoice_transport_ids(v_inv.id));
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into v_t2 from public.b2_flow(v_bat.id) f where f.record_type = '2';
  assert substring(v_t2 from 79 for 1) = '4',
    format('Une exonération ALD (4) doit être transmise telle quelle, lu « %s ».', substring(v_t2 from 79 for 1));
end
$$;

-- Le cas 15 porte les adresses du cahier (p. 24-25), dans le bon sens.
do $$
declare
  v_s jsonb := (select scenario from public.cnda_case_library where case_code = '15');
begin
  assert v_s -> 'transports' -> 0 ->> 'origin_address' = 'Rue de la Gare, 38300 Bourgoin-Jallieu'
     and v_s -> 'transports' -> 0 ->> 'destination_address' = 'CH de Valence, 179 Bd Maréchal Juin, 26000 Valence'
     and v_s -> 'transports' -> 1 ->> 'origin_address' = 'CH de Valence, 179 Bd Maréchal Juin, 26000 Valence'
     and v_s -> 'transports' -> 1 ->> 'destination_address' = 'Rue de la Gare, 38300 Bourgoin-Jallieu'
     and v_s -> 'transports' -> 2 ->> 'origin_address' = 'Rue de la Gare, 38300 Bourgoin-Jallieu',
    format('Cas 15 : adresses de la bibliothèque différentes du cahier — %s', v_s -> 'transports');
end
$$;

reset role;
rollback;

\echo '   ok'
