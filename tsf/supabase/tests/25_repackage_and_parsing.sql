\echo '-- 25 : reprise d''un lot rejeté et enregistrement de l''analyse des retours'

-- ---------------------------------------------------------------------------
-- « Le serveur Frontal archive les lots reçus sur une période de 160 jours.
--   Pendant toute cette période de rétention, il convient de faire évoluer le
--   n° de lot à chaque transmission. »
--
-- Le test technique du cahier provoque exprès un rejet global. Sans opération
-- de reprise, on est bloqué le jour où le message de service revient : les
-- factures restent prisonnières du lot rejeté, et renvoyer le même rang serait
-- refusé par le Frontal.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b0000000-0000-0000-0000-000000000101';
  c_inv constant uuid := 'b0000000-0000-0000-0000-000000000102';
  c_bat constant uuid := 'b0000000-0000-0000-0000-000000000103';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_file public.transmission_files;
  v_new  public.transmission_batches;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at,
    departure_at, arrival_at, direction, origin_insee, destination_insee,
    distance_km, driver_id, vehicle_id, passenger_count
  ) values (
    c_job, v_comp, v_pat, 'taxi', 'termine', 'Grenoble', 'Bourgoin-Jallieu',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
    'aller', '38185', '38053', 68, v_drv, v_car, 1
  );
  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on,
    prescriber_id, coverage_rate, health_fund_id
  ) values (
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-RP-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-RP-0001', 'transport', 'brouillon',
    'Reprise', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-901', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  v_file := public.build_b2_file(c_bat);

  -- --- Un lot jamais transmis se corrige, il ne se reprend pas -------------
  assert test.raises(format($q$select public.repackage_batch('%s')$q$, c_bat),
                     'batch_never_sent'),
    'Un lot jamais transmis ne doit pas se reprendre : il n''y a rien à remplacer.';

  perform public.record_transmission_attempt(c_bat, 'manuel', 'accepte', 'export');

  -- --- Un lot transmis et sans retour est en ATTENTE, pas en échec ---------
  --
  -- Le reprendre reviendrait à transmettre deux fois la même facture, ce que le
  -- CNDA compte comme une anomalie.
  assert test.raises(format($q$select public.repackage_batch('%s')$q$, c_bat),
                     'batch_not_rejected'),
    'Un lot en attente de retour ne doit pas se reprendre.';

  -- --- Le message de service arrive : la reprise devient possible ----------
  perform public.import_return_file(
    'MESSAGE-2111.txt',
    split_part(v_file.content, E'\n', 1) || E'\nNUMERO EMETTEUR INCONNU',
    'message_service', '2111');

  assert app.batch_teletransmission_status(c_bat) = 'message_de_service',
    'Le lot doit être signalé rejeté en bloc par le message de service.';

  v_new := public.repackage_batch(c_bat, 'Message de service 2111 : émetteur inconnu.');

  -- Un rang NEUF : c'est tout l'objet de l'opération.
  assert v_new.number <> 'LOT-2026-901',
    format('Le lot de reprise doit porter un rang neuf, obtenu « %s ».', v_new.number);
  assert v_new.status = 'prepare', 'Le lot de reprise repart à « préparé ».';
  assert v_new.repackaged_from = c_bat,
    'Le lot de reprise doit désigner celui qu''il remplace, sans quoi deux lots pour une même facture ressemblent à une double facturation.';
  assert v_new.repackage_reason like '%2111%',
    'Le motif de la reprise doit être conservé.';

  -- L'ancien est clos, et ses factures libérées.
  assert (select status from public.transmission_batches where id = c_bat) = 'rejete',
    'Le lot fautif doit être clos.';
  assert (select count(*) from public.transmission_batch_invoices
           where batch_id = v_new.id and invoice_id = c_inv) = 1,
    'Le lot de reprise doit porter exactement les factures de l''ancien.';

  -- Et il produit son propre fichier, avec sa propre identification.
  perform public.build_b2_file(v_new.id);
  assert (select b2_file_id from public.teletransmissions where batch_id = v_new.id)
       <> (select b2_file_id from public.teletransmissions where batch_id = c_bat),
    'Le lot de reprise doit porter une identification de fichier différente.';

  -- Le contrôle avant envoi ne doit PAS crier au rang réutilisé : c'est
  -- précisément ce que la reprise a évité.
  assert not exists (select 1 from public.b2_file_preflight(v_new.id)
                      where code = 'batch.number_reused'),
    'Le lot de reprise porte un rang neuf : le contrôle ne doit rien signaler.';

  -- --- Un lot accepté ne se reprend pas ------------------------------------
  perform public.record_transmission_attempt(v_new.id, 'manuel', 'accepte', 'export');
  perform public.set_transmission_batch_status(v_new.id, 'accepte');
  assert test.raises(format($q$select public.repackage_batch('%s')$q$, v_new.id),
                     'batch_accepted'),
    'Un lot accepté ne doit pas se reprendre.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le résultat d'analyse s'écrit par une seule porte, et doit être cohérent.
--
-- Le parseur qui la franchira n'est pas écrit : ETS-DT-003 manque. La porte,
-- elle, est posée — le jour venu, il n'y aura ni table à connaître ni colonne à
-- choisir.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  r public.return_files;
  v public.return_files;
begin
  r := public.import_return_file('retour-libre.txt', 'contenu non structuré');
  assert not r.parsed, 'Un retour tout juste relevé n''est pas analysé.';

  -- Une analyse échouée DOIT dire pourquoi : « parsed = false » sans motif
  -- laisserait croire que le parseur n'a jamais tourné.
  assert test.raises(format($q$
    select public.record_return_parsing('%s', false, 'X', '')
  $q$, r.id), 'parsing_result_unexplained'),
    'Une analyse échouée sans motif a été acceptée.';

  -- Une analyse réussie ne porte pas de code d'échec.
  assert test.raises(format($q$
    select public.record_return_parsing('%s', true, 'X', '')
  $q$, r.id), 'parsing_result_inconsistent'),
    'Une analyse réussie portant un code d''échec a été acceptée.';

  -- C'est le résultat que le parseur d'attente rendra tant que la
  -- documentation manque.
  v := public.record_return_parsing(
    r.id, false, 'SPEC_ABSENTE',
    'Contenu conservé sans analyse : la documentation ETS-DT-003 n''a pas été communiquée.');
  assert not v.parsed and v.parse_error_code = 'SPEC_ABSENTE',
    'Le motif d''absence d''analyse doit être conservé.';

  v := public.record_return_parsing(r.id, true);
  assert v.parsed and v.parse_error_code = '' and v.parse_error_message = '',
    'Une analyse réussie doit effacer le motif d''échec précédent.';

  -- Le contenu reçu, lui, ne bouge jamais.
  assert v.content = 'contenu non structuré',
    'Le contenu brut doit survivre à toutes les analyses.';
end
$$;

reset role;
rollback;

\echo '   ok'
