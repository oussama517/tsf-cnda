\echo '-- 34 : plafond de 999 factures par lot'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- La zone « nombre de factures » du type 6 fait trois caractères. Un lot de
-- mille factures se serait déclaré à cent, et le contrôle avant envoi l'aurait
-- refusé — bruyamment, mais tard, et sans nommer la cause.
--
-- Le test vérifie les deux faces : que le plafond refuse, et qu'il ne gêne pas
-- en deçà.
-- ---------------------------------------------------------------------------
begin;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_bat constant uuid := 'b3000000-0000-0000-0000-000000000003';
  v_comp uuid;
  v_inv  uuid;
  i      integer;
begin
  select id into v_comp from public.companies where name = 'TAXIS CNDA';

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-734', 'prepare');

  -- On remplit le lot jusqu'au plafond. Les factures sont volontairement
  -- minimales : ce qui est éprouvé ici est le compte, pas la tarification.
  for i in 1..999 loop
    v_inv := gen_random_uuid();
    insert into public.invoices (
      id, company_id, number, kind, status, title, amount_cents,
      issued_on, forfait_kind, coverage_rate, advance_waiver
    ) values (
      v_inv, v_comp, format('F-T34-%s', lpad(i::text, 4, '0')), 'transport',
      'brouillon', 'Plafond', 0, date '2025-07-01', 'fx1', 65, 'partielle'
    );
    insert into public.transmission_batch_invoices
      (batch_id, invoice_id, company_id, batch_status)
    values (c_bat, v_inv, v_comp, 'prepare');
  end loop;

  assert (select count(*) from public.transmission_batch_invoices
           where batch_id = c_bat) = 999,
    'Le plafond ne doit pas gêner en deçà : 999 factures doivent entrer.';

  -- La millième est refusée, et le motif nomme la règle.
  v_inv := gen_random_uuid();
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    v_inv, v_comp, 'F-T34-1000', 'transport', 'brouillon',
    'Plafond', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );

  assert test.raises(format($q$insert into public.transmission_batch_invoices
      (batch_id, invoice_id, company_id, batch_status)
    values ('%s', '%s', '%s', 'prepare')$q$, c_bat, v_inv, v_comp),
    'batch_invoice_ceiling'),
    'La millième facture d''un lot doit être refusée : ETS-DT-003 [0611] impose de créer un second lot.';

  -- Un autre lot l'accueille sans difficulté : le plafond est par lot, comme
  -- le document le dit, et non par société ni par jour.
  insert into public.transmission_batches (id, company_id, number, status)
  values (gen_random_uuid(), v_comp, 'LOT-2026-735', 'prepare');
  insert into public.transmission_batch_invoices
    (batch_id, invoice_id, company_id, batch_status)
  select id, v_inv, v_comp, 'prepare'
  from public.transmission_batches where number = 'LOT-2026-735';

  assert (select count(*) from public.transmission_batch_invoices bi
          join public.transmission_batches b on b.id = bi.batch_id
          where b.number = 'LOT-2026-735') = 1,
    'La facture refusée par un lot plein doit entrer dans le lot suivant.';
end
$$;

rollback;

\echo '   ok'
