\echo '-- 07 : télétransmissions et retours NOEMIE'

begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_ids     uuid[];
  v_batch   public.transmission_batches;
  v_again   public.transmission_batches;
  v_other   public.transmission_batches;
  v_year    text := to_char(now(), 'YYYY');
begin
  select array_agg(i.id order by i.id) into v_ids
  from public.invoices i
  where i.status = 'a_facturer' and i.kind = 'transport';
  assert cardinality(v_ids) = 5, 'Le seed ne fournit pas 5 factures à facturer.';

  v_batch := public.create_transmission_batch(v_ids);
  assert v_batch.status = 'prepare', 'Un lot créé doit être à l''état « préparé ».';
  assert v_batch.number = 'LOT-' || v_year || '-046',
    format('Numéro de lot attendu LOT-%s-046, obtenu %s', v_year, v_batch.number);
  assert (select count(*) from public.transmission_batch_invoices
          where batch_id = v_batch.id) = 5,
    'Le lot ne contient pas les 5 factures.';

  -- Idempotence : le même appel renvoie le même lot, sans doublon.
  v_again := public.create_transmission_batch(v_ids);
  assert v_again.id = v_batch.id, 'Un second appel a créé un lot en double.';
  assert (select count(*) from public.transmission_batches) = 3,
    'Le nombre de lots a augmenté lors d''un appel rejoué.';

  -- Une facture déjà dans un lot actif ne peut pas entrer dans un second lot.
  assert test.raises(
    format($q$select public.create_transmission_batch(array['%s']::uuid[])$q$, v_ids[1]),
    'invoice_already_batched'
  ), 'Une facture a pu être placée dans deux lots actifs.';

  -- L'index partiel reste l'autorité, même si l'on contourne la fonction.
  assert test.raises(
    format($q$insert into public.transmission_batch_invoices
                (batch_id, invoice_id, company_id, batch_status)
              values ('%s', '%s', '10000000-0000-0000-0000-000000000001', 'prepare')$q$,
           '80000000-0000-0000-0000-000000000045', v_ids[1])
  ), 'L''index d''unicité des lots actifs n''a pas joué son rôle.';

  -- Une facture non éligible (déjà payée) est refusée.
  assert test.raises(
    $q$select public.create_transmission_batch(
         array['70000000-0000-0000-0000-000000000080']::uuid[])$q$,
    'invoice_not_eligible'
  ), 'Une facture payée a pu être mise en lot.';

  assert test.raises(
    $q$select public.create_transmission_batch(array[]::uuid[])$q$, 'empty_batch'
  ), 'Un lot vide a été accepté.';

  -- Cycle de vie simulé : préparé -> envoyé -> accepté.
  --
  -- Depuis le 2026-08-29, un lot ne peut plus être marqué envoyé sans que son
  -- fichier B2 ait été produit : le contraire laisserait croire à une
  -- transmission qui n'a jamais eu lieu, et l'absence de retour NOEMIE
  -- resterait inexplicable.
  assert test.raises(
    format($q$select public.set_transmission_batch_status('%s', 'envoye')$q$, v_batch.id),
    'b2_file_missing'
  ), 'Un lot sans fichier B2 a pu être marqué envoyé.';
  perform public.build_b2_file(v_batch.id);

  v_batch := public.set_transmission_batch_status(v_batch.id, 'envoye');
  assert v_batch.status = 'envoye' and v_batch.sent_at is not null,
    'Le passage à « envoyé » n''a pas horodaté l''envoi.';
  assert test.raises(
    format($q$select public.set_transmission_batch_status('%s', 'prepare')$q$, v_batch.id),
    'invalid_batch_transition'
  ), 'Un lot envoyé a pu revenir à « préparé ».';
  v_batch := public.set_transmission_batch_status(v_batch.id, 'accepte');
  assert v_batch.status = 'accepte', 'Le passage à « accepté » a échoué.';

  -- Le statut du lot s'est propagé dans la table de liaison.
  assert (select count(*) from public.transmission_batch_invoices
          where batch_id = v_batch.id and batch_status = 'accepte') = 5,
    'Le statut du lot ne s''est pas propagé à la table de liaison.';

  -- Un lot rejeté relâche ses factures, qui redeviennent éligibles.
  v_other := public.set_transmission_batch_status('80000000-0000-0000-0000-000000000045', 'rejete');
  assert v_other.status = 'rejete', 'Le passage à « rejeté » a échoué.';
  assert (select count(*) from public.transmission_batch_invoices
          where batch_id = v_other.id and batch_status = 'rejete') = 2,
    'Le rejet ne s''est pas propagé à la table de liaison.';
end
$$;

-- Retours NOEMIE : l'enregistrement est idempotent.
do $$
declare
  v_row   public.noemie_returns;
  v_count integer;
begin
  select count(*) into v_count from public.noemie_returns;

  v_row := public.register_noemie_return(
    'N-2481', 'traite', '80000000-0000-0000-0000-000000000044', null, 'Retour retraité');
  assert v_row.status = 'traite', 'Le retour NOEMIE n''a pas été mis à jour.';
  assert (select count(*) from public.noemie_returns) = v_count,
    'Rejouer un retour NOEMIE a créé un doublon.';

  assert test.raises(
    $q$select public.register_noemie_return('N-9999', 'accepte', null, null, '')$q$,
    'noemie_target_required'
  ), 'Un retour NOEMIE sans lot ni facture a été accepté.';
end
$$;

reset role;
rollback;
\echo '   ok'
