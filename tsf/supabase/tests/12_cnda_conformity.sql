\echo '-- 12 : conformité CNDA (traçabilité du barème, cas non passants, flux B2)'

-- ---------------------------------------------------------------------------
-- Traçabilité du barème — cahier de test § 2.7 « Sécurisation des données de
-- facturation » : « impossibilité de modifier les données historisées ».
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  v_future  uuid;
  v_touched integer;
begin
  -- Un barème en vigueur est en lecture seule. Il a pu tarifer une facture :
  -- le réécrire réécrirait l'histoire.
  assert test.raises($q$
    update public.company_tariffs set amount_cents = 9999 where code = 'fx'
  $q$, 'tariff_historised'),
    'Le montant d''un barème en vigueur a pu être modifié.';

  assert test.raises($q$
    update public.company_tariffs set effective_from = current_date where code = 'fx'
  $q$, 'tariff_historised'),
    'La date d''effet d''un barème en vigueur a pu être déplacée.';

  assert test.raises($q$
    delete from public.company_tariffs where code = 'fx'
  $q$, 'tariff_historised'),
    'Un barème en vigueur a pu être supprimé.';

  -- Seule exception : poser la date de fin, puisque c'est ainsi qu'un avenant
  -- ferme le barème précédent.
  update public.company_tariffs
     set effective_to = current_date + 30
   where company_id = c_company and code = 'fx';
  get diagnostics v_touched = row_count;
  assert v_touched = 1, 'Fermer un barème par un avenant a été refusé.';

  -- Mais elle ne se déplace pas ensuite.
  assert test.raises($q$
    update public.company_tariffs set effective_to = current_date + 60 where code = 'fx'
  $q$, 'tariff_historised'),
    'La date de fin d''un barème historisé a pu être déplacée.';

  -- Un barème À VENIR n'a encore rien tarifé : il reste corrigeable.
  insert into public.company_tariffs (company_id, code, amount_cents, effective_from)
  values (c_company, 'fx', 2600, current_date + 30)
  returning id into v_future;

  update public.company_tariffs set amount_cents = 2700 where id = v_future;
  get diagnostics v_touched = row_count;
  assert v_touched = 1, 'Un barème à venir n''a pas pu être corrigé.';

  delete from public.company_tariffs where id = v_future;
  get diagnostics v_touched = row_count;
  assert v_touched = 1, 'Un barème à venir n''a pas pu être supprimé.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Cas non passant NP 02 : refuser le transport partagé, c'est payer directement
-- SANS dispense d'avance de frais. Le formulaire l'énonce mot pour mot.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_target constant uuid := '70000000-0000-0000-0000-000000000091';
begin
  assert test.raises(format($q$
    update public.invoices
       set shared_transport_refused = true, advance_waiver = 'totale', direct_payment = true
     where id = '%s'
  $q$, c_target)),
    'Refus du transport partagé et dispense d''avance ont pu coexister.';

  assert test.raises(format($q$
    update public.invoices
       set shared_transport_refused = true, advance_waiver = 'aucune', direct_payment = false
     where id = '%s'
  $q$, c_target)),
    'Refus du transport partagé sans paiement direct a été accepté.';

  -- La combinaison conforme passe.
  update public.invoices
     set shared_transport_refused = true, advance_waiver = 'aucune', direct_payment = true
   where id = c_target;
  assert (select shared_transport_refused from public.invoices where id = c_target),
    'La combinaison conforme au formulaire a été refusée.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Cas non passant NP 03 : on ne refuse pas le transport partagé en transportant
-- deux patients. La règle croise facture et transport : elle est portée par le
-- contrôle de complétude, qui désigne le trajet fautif.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_leg1  constant uuid := '50000000-0000-0000-0000-000000000002';
  v_rows  integer;
begin
  assert (select count(*) from public.b2_invoice_readiness(c_ready) where severity = 'error') = 0,
    'La facture de démonstration devrait être complète.';

  update public.invoices
     set shared_transport_refused = true, advance_waiver = 'aucune', direct_payment = true
   where id = c_ready;
  update public.transport_jobs set passenger_count = 2 where id = c_leg1;

  select count(*) into v_rows
  from public.b2_invoice_readiness(c_ready)
  where code = 'transport.shared_refusal_conflict' and source_id = c_leg1;

  assert v_rows = 1,
    'Refuser le transport partagé avec deux patients n''a pas été signalé.';

  -- La validation refuse, et n'écrit aucun instantané.
  assert test.raises(format($q$select public.validate_invoice('%s')$q$, c_ready), 'invoice_incomplete'),
    'Une facture contredisant le cas NP 03 a été validée.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le barème doit être résolvable : sans caisse d'ADS, ni le seuil de trajet
-- seul ni les suppléments forfaitaires ne peuvent être trouvés.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
begin
  update public.vehicles set ads_local_organisme = ''
   where id = 'a1000000-0000-0000-0000-000000000001';

  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'vehicle.ads_organisme_missing'
  ), 'Un véhicule sans caisse d''ADS n''empêche pas la facturation.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Flux B2 : la fenêtre de 90 jours du serveur Frontal du CNDA.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_batch constant uuid := '80000000-0000-0000-0000-000000000045';  -- statut envoye
  v_new   public.transmission_batches;
  v_id    uuid;
begin
  -- Un lot préparé il y a plus de 90 jours serait rejeté en bloc par le
  -- Frontal : le refuser ici évite un rejet découvert par message de service.
  insert into public.transmission_batches (company_id, number, status, prepared_at)
  values ('10000000-0000-0000-0000-000000000001', 'LOT-ANCIEN-001', 'prepare',
          now() - interval '120 days')
  returning id into v_id;

  perform public.build_b2_file(v_id);
  assert test.raises(
    format($q$select public.set_transmission_batch_status('%s', 'envoye')$q$, v_id),
    'batch_too_old'
  ), 'Un lot vieux de 120 jours a pu être transmis.';

  -- Un lot récent passe.
  insert into public.transmission_batches (company_id, number, status, prepared_at)
  values ('10000000-0000-0000-0000-000000000001', 'LOT-RECENT-001', 'prepare',
          now() - interval '10 days')
  returning id into v_id;

  perform public.build_b2_file(v_id);
  v_new := public.set_transmission_batch_status(v_id, 'envoye');
  assert v_new.status = 'envoye', 'Un lot récent n''a pas pu être transmis.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Instantané : les champs ajoutés doivent y figurer, sans quoi la facture ne
-- serait pas régénérable à l'identique.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  v_payload jsonb;
begin
  v_payload := public.b2_invoice_payload(c_ready);

  assert v_payload #>> '{company,b2_agreement_number}' is not null,
    'Le numéro d''agrément n''est pas figé dans l''instantané.';
  assert v_payload #>> '{beneficiary,address}' is not null,
    'L''adresse postale du bénéficiaire n''est pas figée dans l''instantané.';
  assert v_payload #>> '{beneficiary,birth_rank}' is not null,
    'Le rang de naissance n''est pas figé dans l''instantané.';
  assert v_payload #>> '{transports,0,vehicle,ads_local_organisme}' is not null,
    'La caisse de l''ADS n''est pas figée dans l''instantané : le barème appliqué ne serait pas reconstituable.';
  assert v_payload #>> '{transports,0,vehicle,ads_department}' is not null,
    'Le département d''ADS n''est pas figé dans l''instantané.';
end
$$;

reset role;
rollback;
\echo '   ok'
