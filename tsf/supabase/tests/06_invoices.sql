\echo '-- 06 : moteur de facturation (transitions, numérotation, centimes)'

begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_invoice uuid := '70000000-0000-0000-0000-000000000090';  -- statut a_facturer
  v_paid    uuid := '70000000-0000-0000-0000-000000000080';  -- statut payee
  v_row     public.invoices;
begin
  -- Transitions interdites depuis « à facturer ».
  assert test.raises(
    format($q$select public.transition_invoice('%s', 'payee')$q$, v_invoice),
    'invalid_invoice_transition'
  ), 'Une facture a pu passer de « à facturer » directement à « payée ».';
  assert test.raises(
    format($q$select public.transition_invoice('%s', 'rejetee')$q$, v_invoice),
    'invalid_invoice_transition'
  ), 'Une facture a pu passer de « à facturer » directement à « rejetée ».';

  -- Un état terminal le reste.
  assert test.raises(
    format($q$select public.transition_invoice('%s', 'a_facturer')$q$, v_paid),
    'invalid_invoice_transition'
  ), 'Une facture payée a pu être ramenée à « à facturer ».';

  -- Chemin nominal : à facturer -> envoyée -> payée.
  v_row := public.transition_invoice(v_invoice, 'envoyee');
  assert v_row.status = 'envoyee', 'La transition vers « envoyée » a échoué.';
  v_row := public.transition_invoice(v_invoice, 'payee');
  assert v_row.status = 'payee', 'La transition vers « payée » a échoué.';

  -- Idempotence : rejouer la même transition ne lève pas d'erreur.
  v_row := public.transition_invoice(v_invoice, 'payee');
  assert v_row.status = 'payee', 'Une transition rejouée a échoué.';

  -- Une facture d'une autre société est simplement introuvable : la RLS ne
  -- laisse même pas fuiter son existence.
  assert test.raises(
    $q$select public.transition_invoice('71000000-0000-0000-0000-000000000001', 'envoyee')$q$,
    'invoice_not_found'
  ), 'Une facture d''une autre société a été atteinte par transition_invoice().';
end
$$;

rollback;

-- Numérotation : unique par société, et deux sociétés peuvent porter le même
-- numéro sans conflit.
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_number text;
  v_year   text := to_char(now(), 'YYYY');
  v_highest integer;
begin
  -- La numérotation est MONOTONE, jamais réutilisée : c'est ce qui garantit
  -- qu'un numéro identifie une facture et une seule pendant les 160 jours de
  -- rétention du serveur Frontal.
  --
  -- Un numéro attendu en dur mesurait en réalité combien de factures la base
  -- avait déjà vues, et devenait faux dès qu'un test d'intégration en créait
  -- une. On éprouve donc la règle, pas le compteur.
  select coalesce(max(substring(i.number from '[0-9]+$')::integer), 0)
    into v_highest
  from public.invoices i
  where i.company_id = '10000000-0000-0000-0000-000000000001'
    and i.number like 'F-' || v_year || '-%';

  v_number := public.next_invoice_number('transport');
  assert v_number ~ ('^F-' || v_year || '-[0-9]{3,}$'),
    format('Numéro de facture mal formé : %s', v_number);
  assert substring(v_number from '[0-9]+$')::integer = v_highest + 1,
    format('Numéro attendu %s, obtenu %s', v_highest + 1, v_number);
  -- Rappelée sans écriture entre-temps, elle rend le même numéro : elle
  -- réserve un rang, elle ne le consomme pas.
  assert public.next_invoice_number('transport') = v_number,
    'La numérotation a consommé un rang sans qu''aucune facture soit créée.';

  select coalesce(max(substring(i.number from '[0-9]+$')::integer), 0)
    into v_highest
  from public.invoices i
  where i.company_id = '10000000-0000-0000-0000-000000000001'
    and i.number like 'FL-' || v_year || '-%';

  v_number := public.next_invoice_number('libre');
  assert v_number ~ ('^FL-' || v_year || '-[0-9]{3,}$'),
    format('Numéro de facture libre mal formé : %s', v_number);
  assert substring(v_number from '[0-9]+$')::integer = v_highest + 1,
    format('Numéro libre attendu %s, obtenu %s', v_highest + 1, v_number);

  -- Le doublon de numéro dans une même société est refusé par la contrainte.
  assert test.raises(
    format($q$insert into public.invoices (company_id, number, title, amount_cents)
              values ('10000000-0000-0000-0000-000000000001', 'F-%s-090', 'x', 100)$q$, v_year)
  ), 'Un numéro de facture a pu être dupliqué dans la même société.';

  -- Les montants sont des entiers : aucun arrondi flottant possible. La facture
  -- à facturer de la société B est écartée par la RLS, ce qu'exige « agrégats
  -- calculés sur la seule société connectée ».
  --
  -- La somme est passée de 49700 à 50948 le 2026-08-29 : F-…-090 ne porte plus
  -- des lignes écrites à la main mais celles que produit le barème, comme
  -- l'impose le § 9.2 du cahier des charges consolidé. Le chiffre suit le
  -- moteur, il ne le contraint pas.
  --
  -- Le total porte sur les factures du JEU DOCUMENTÉ, désignées par leur
  -- identifiant : les tests d'intégration en créent d'autres, et un total sur
  -- l'ensemble mesurerait leur passage plutôt que le moteur.
  assert (select coalesce(sum(amount_cents), 0) from public.invoices
           where status = 'a_facturer' and id::text like '70000000-%') = 50948,
    'Le total des factures à facturer ne correspond pas aux centimes attendus.';

  assert test.raises(
    $q$insert into public.invoices (company_id, number, title, amount_cents)
       values ('10000000-0000-0000-0000-000000000001', 'F-NEG-001', 'x', -1)$q$
  ), 'Une facture au montant négatif a été acceptée.';
end
$$;

reset role;
rollback;

-- La société B réutilise sans conflit un numéro déjà pris par la société A.
begin;
set local role authenticated;
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  v_year text := to_char(now(), 'YYYY');
begin
  insert into public.invoices (company_id, number, title, amount_cents)
  values ('11000000-0000-0000-0000-000000000002', 'F-' || v_year || '-090', 'Transport', 1000);
  assert true;
end
$$;
reset role;
rollback;
\echo '   ok'
