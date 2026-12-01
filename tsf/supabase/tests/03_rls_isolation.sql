\echo '-- 03 : isolation multi-société (A invisible et immuable depuis B)'

begin;
set local role authenticated;
-- Session de l'administrateur de la société B.
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_rows integer;
begin
  -- Lecture : rien de la société A ne doit apparaître.
  assert (select count(*) from public.transport_jobs
          where company_id = '10000000-0000-0000-0000-000000000001') = 0,
    'La société B voit les transports de la société A.';
  assert (select count(*) from public.invoices
          where company_id = '10000000-0000-0000-0000-000000000001') = 0,
    'La société B voit les factures de la société A.';
  assert (select count(*) from public.patients
          where company_id = '10000000-0000-0000-0000-000000000001') = 0,
    'La société B voit les patients de la société A.';
  assert (select count(*) from public.companies
          where id = '10000000-0000-0000-0000-000000000001') = 0,
    'La société B voit la fiche de la société A.';
  assert (select count(*) from public.profiles
          where company_id = '10000000-0000-0000-0000-000000000001') = 0,
    'La société B voit les profils de la société A.';

  -- B ne voit bien que ses propres données.
  assert (select count(*) from public.transport_jobs) = 1,
    'La société B ne voit pas exactement ses propres transports.';

  -- Écriture : une mise à jour ciblant A ne doit toucher aucune ligne.
  update public.invoices set title = 'PIRATÉ'
   where id = '70000000-0000-0000-0000-000000000086';
  get diagnostics v_rows = row_count;
  assert v_rows = 0, 'La société B a pu modifier une facture de la société A.';

  update public.patients set city = 'PIRATÉ'
   where company_id = '10000000-0000-0000-0000-000000000001';
  get diagnostics v_rows = row_count;
  assert v_rows = 0, 'La société B a pu modifier un patient de la société A.';

  -- Suppression : idem.
  delete from public.transport_jobs
   where company_id = '10000000-0000-0000-0000-000000000001';
  get diagnostics v_rows = row_count;
  assert v_rows = 0, 'La société B a pu supprimer un transport de la société A.';

  -- Insertion : impossible de déposer une ligne chez A, même en fournissant
  -- explicitement son company_id. C'est le cas « ne jamais accepter aveuglément
  -- un company_id envoyé par le client ».
  assert test.raises(
    $q$insert into public.patients (company_id, first_name, last_name)
       values ('10000000-0000-0000-0000-000000000001', 'Intrus', 'Malveillant')$q$
  ), 'La société B a pu insérer un patient dans la société A.';

  -- Et une facture ne peut pas être « déménagée » vers une autre société.
  assert test.raises(
    $q$update public.invoices
          set company_id = '10000000-0000-0000-0000-000000000001'
        where company_id = '11000000-0000-0000-0000-000000000002'$q$
  ), 'Une facture a pu être transférée vers une autre société.';
end
$$;

reset role;
rollback;

-- Symétrie : la société A ne voit pas davantage la société B.
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;
do $$
begin
  assert (select count(*) from public.companies
          where id = '11000000-0000-0000-0000-000000000002') = 0,
    'La société A voit la fiche de la société B.';
  assert (select count(*) from public.invoices
          where company_id = '11000000-0000-0000-0000-000000000002') = 0,
    'La société A voit les factures de la société B.';
end
$$;
reset role;
rollback;
\echo '   ok'
