\echo '-- 35 : avis de remise et de non-remise, seule preuve d''acheminement des « autres PS »'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Il n'y a pas d'ARL pour les « autres PS » : les trois documents le disent
-- chacun de leur côté. L'avis de remise et l'avis de non-remise sont donc nos
-- seules preuves d'acheminement, et ETS-DT-001 § 4.1.6 en fait une obligation
-- d'émission.
--
-- Sans eux, un lot jamais remis serait resté indéfiniment en « attente_rsp »,
-- strictement indistinguable d'un lot en cours de liquidation. C'était la panne
-- silencieuse la plus probable de toute la chaîne.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b4000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'b4000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'b4000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_env  record;
  v_cls  record;
  v_ret  public.return_files;
  v_dsn  jsonb;
  v_corps text;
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T35-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T35-0001', 'transport', 'brouillon',
    'Avis d''acheminement', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-735', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  select * into v_env from public.b2_smtp_envelope(c_bat);
  perform public.record_transmission_attempt(
    c_bat, 'manuel', 'accepte', 'file-735', '', '', 'cle-35-a', v_env.subject);

  -- Le lot est parti, rien n'est revenu : il attend son RSP.
  assert app.batch_teletransmission_status(c_bat) = 'attente_rsp',
    format('Un lot transmis sans retour attend son RSP, obtenu « %s ».',
           app.batch_teletransmission_status(c_bat));

  -- === Un avis de non-remise, tel que le réseau l'émet =====================
  --
  -- RFC 3462 pour l'enveloppe, RFC 3464 pour le champ Action. Aucune forme
  -- propre au Réseau SESAM-Vitale n'est supposée.
  v_dsn := jsonb_build_object(
    'Content-Type', 'multipart/report; report-type=delivery-status; boundary="x"',
    'In-Reply-To', v_env.subject,
    'From', 'MAILER-DAEMON@348.01.rss.fr');
  v_corps := 'Reporting-MTA: dns; frontal.rss.fr' || E'\n'
          || 'Final-Recipient: rfc822; 01348@348.01.rss.fr' || E'\n'
          || 'Action: failed' || E'\n'
          || 'Status: 5.1.1';

  select * into v_cls from public.classify_return_file(
    'avis-non-remise.txt', v_corps, v_env.subject, v_dsn);

  assert v_cls.kind = 'avis_non_remise',
    format('Un rapport d''acheminement en échec est un avis de non-remise, obtenu « %s ».', v_cls.kind);
  assert v_cls.batch_id = c_bat,
    'L''avis cite notre sujet en In-Reply-To : il doit se rattacher au lot.';
  assert v_cls.rationale like '%PAS parvenu%',
    format('Le motif doit dire que le message n''est pas arrivé, obtenu « %s ».', v_cls.rationale);

  -- Et surtout : un avis n'a AUCUN enregistrement B2 de 128 caractères. C'est
  -- exactement ce que l'ancienne chaîne ne savait pas traiter — elle le rangeait
  -- en « inconnu » sans l'avoir regardé.
  assert length(split_part(v_corps, E'\n', 1)) <> 128,
    'Un avis est un message MIME, jamais un fichier B2 : c''est tout le problème qu''il posait.';

  v_ret := public.import_return_file('avis-non-remise.txt', v_corps, null, '',
                                     v_env.subject, v_dsn);
  assert v_ret.kind = 'avis_non_remise', 'L''avis importé garde sa famille.';
  assert v_ret.batch_id = c_bat, 'L''avis importé reste rattaché à son lot.';

  -- === Le lot cesse de ressembler à un lot en attente ======================
  assert app.batch_teletransmission_status(c_bat) = 'non_remis',
    format('Un lot dont la non-remise est attestée doit se distinguer d''un lot en attente, obtenu « %s ».',
           app.batch_teletransmission_status(c_bat));
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- L'avis positif, et l'ordre de traitement.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_dsn jsonb;
begin
  -- Un rapport positif vaut preuve de remise : pour un « autres PS », c'est la
  -- seule qui existe, faute d'ARL.
  v_dsn := jsonb_build_object(
    'Content-Type', 'multipart/report; report-type=delivery-status');
  assert app.delivery_notice_kind(v_dsn, 'Action: delivered') = 'avis_remise',
    'Un rapport d''acheminement positif est un avis de remise.';
  assert app.delivery_notice_kind(v_dsn, 'Action: relayed') = 'avis_remise',
    'Un relais accepté vaut remise.';

  -- « delayed » n'est pas un échec définitif : il ne doit rien conclure.
  assert app.delivery_notice_kind(v_dsn, 'Action: delayed') is null,
    'Un retard n''est pas une non-remise : le retour doit rester non conclusif.';

  -- Un message qui n'est pas un rapport d'acheminement n'en devient pas un
  -- parce qu'il contient le mot « failed ».
  assert app.delivery_notice_kind('{}'::jsonb, 'Action: failed') is null,
    'Sans en-tête de rapport d''acheminement, aucune famille n''est conclue : un parseur qui doute répond non.';

  -- Une passerelle qui n'expose le type que dans la description reste comprise.
  assert app.delivery_notice_kind(
           jsonb_build_object('Content-Description', 'Delivery Status Notification'),
           'Action: failed') = 'avis_non_remise',
    'La description de contenu suffit quand le Content-Type ne porte pas le paramètre.';
end
$$;

reset role;
rollback;

\echo '   ok'
