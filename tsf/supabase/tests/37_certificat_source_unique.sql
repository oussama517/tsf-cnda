\echo '-- 37 : une seule source pour le certificat de chiffrement'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le transport lisait une variable d'environnement, l'écran d'état lisait une
-- table. Deux lectures d'un même fait, et c'est toujours celle qu'on ne regarde
-- pas qui part sur le réseau.
--
-- Ce qui est éprouvé ici est le bout SQL de la chaîne : que la sélection ait
-- une règle unique, que l'écran d'état l'emprunte, et que le journal conserve
-- ce sur quoi l'envoi a reposé. Le bout transport — « le certificat retenu est
-- celui qui chiffre » — est éprouvé côté Node, en relisant le DER de l'objet
-- CMS produit.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp   uuid;
  v_bal    constant text := '01348@348.01.rss.fr';
  v_cert   public.gie_certificates;
  v_cert2  public.gie_certificates;
  v_ac     public.gie_certificates;
  v_sel    record;
  r        record;
begin
  select id into v_comp from public.companies limit 1;

  -- === Sans rien, la sélection refuse et dit pourquoi =====================
  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert not v_sel.retenu, 'Sans certificat, rien ne peut être retenu.';
  assert v_sel.motif like '%Aucun certificat%',
    format('Le motif doit nommer l''absence, obtenu « %s ».', v_sel.motif);

  -- === Une autorité, puis un destinataire =================================
  v_ac := public.import_gie_certificate(
    'autorite', 'VALIDATION', '', 'CN=AC LABO', 'AC01', 'EMPREINTE-AC',
    now() - interval '1 year', now() + interval '5 years', encode('\x3082AC'::bytea, 'base64'));

  v_cert := public.import_gie_certificate(
    'destinataire', 'VALIDATION', v_bal, 'CN=' || v_bal, 'SERIE-A', 'EMPREINTE-A',
    now() - interval '1 day', now() + interval '1 year', encode('\x3082AA'::bytea, 'base64'));

  -- Toujours refusé : aucune liste de révocation ne permet de conclure.
  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert not v_sel.retenu, 'Sans liste de révocation, on ne peut pas établir la non-révocation.';
  assert v_sel.motif like '%prudent%',
    'Le refus doit se dire prudent, et non définitif : le point n''est pas documenté.';

  -- === Avec la liste, le certificat est retenu ============================
  perform public.import_gie_revocation_list(
    'VALIDATION', 'CN=AC LABO', now() - interval '1 day', now() + interval '30 days',
    array['SERIE-Z'], encode('\x3082CC'::bytea, 'base64'));

  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert v_sel.retenu, format('Le certificat devrait être retenu : %s', v_sel.motif);
  assert v_sel.serial = 'SERIE-A', 'Le certificat retenu est celui du destinataire.';
  assert v_sel.fingerprint = 'EMPREINTE-A', 'L''empreinte accompagne la sélection.';
  assert cardinality(v_sel.autorites_base64) = 1,
    'L''autorité installée doit accompagner le certificat.';
  assert v_sel.revocation_source like 'liste de révocation%',
    format('La source du verdict de révocation doit être nommée, obtenu « %s ».',
           v_sel.revocation_source);

  -- === L'ÉCRAN D'ÉTAT MONTRE EXACTEMENT LE MÊME ===========================
  --
  -- C'est le cœur de ce lot : pas une valeur équivalente, la même.
  select * into r from public.gie_campaign_readiness()
   where requirement like 'Certificat%';
  assert r.ready, 'L''écran doit annoncer le prérequis rempli.';
  assert r.detail like '%' || v_sel.fingerprint || '%',
    format('L''écran doit afficher l''empreinte retenue « %s », il affiche « %s ».',
           v_sel.fingerprint, r.detail);
  assert r.detail like '%' || v_sel.serial || '%',
    'L''écran doit afficher le numéro de série retenu.';

  select * into r from public.gie_campaign_readiness()
   where requirement like 'Liste de r%';
  assert r.detail = v_sel.revocation_source,
    'L''écran et le sélecteur doivent nommer la même source de révocation.';

  -- === La rotation ajoute, elle ne corrige pas ============================
  v_cert2 := public.import_gie_certificate(
    'destinataire', 'VALIDATION', v_bal, 'CN=' || v_bal, 'SERIE-B', 'EMPREINTE-B',
    now() - interval '1 hour', now() + interval '2 years', encode('\x3082BB'::bytea, 'base64'));

  assert v_cert2.id <> v_cert.id, 'Une rotation insère une ligne neuve.';
  assert exists (select 1 from public.gie_certificates where id = v_cert.id),
    'L''ancien certificat demeure : le dossier doit pouvoir dire ce qui couvrait quelle période.';
  assert (select fingerprint from public.gie_certificates where id = v_cert.id) = 'EMPREINTE-A',
    'L''ancien certificat n''est pas modifié par la rotation.';

  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert v_sel.serial = 'SERIE-B', 'La sélection prend le plus récemment obtenu.';

  -- Charger deux fois le même n'en crée pas un troisième.
  assert (public.import_gie_certificate(
            'destinataire', 'VALIDATION', v_bal, 'CN=' || v_bal, 'SERIE-B', 'EMPREINTE-B',
            now(), now() + interval '2 years', encode('\x3082BB'::bytea, 'base64'))).id = v_cert2.id,
    'Le chargement est idempotent par empreinte.';

  -- L'immuabilité est éprouvée plus bas, au niveau propriétaire : ici, c'est le
  -- PRIVILÈGE qui refuserait — `authenticated` n'a que le select — et le
  -- déclencheur ne serait jamais atteint.
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Les deux chemins de révocation, et le journal qui en garde trace.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_bal  constant text := '01348@348.01.rss.fr';
  v_cert public.gie_certificates;
  v_sel  record;
begin
  v_cert := public.import_gie_certificate(
    'autorite', 'VALIDATION', '', 'CN=AC LABO', 'AC01', 'EMPREINTE-AC',
    now() - interval '1 year', now() + interval '5 years', encode('\x3082AC'::bytea, 'base64'));

  v_cert := public.import_gie_certificate(
    'destinataire', 'VALIDATION', v_bal, 'CN=' || v_bal, 'SERIE-R', 'EMPREINTE-R',
    now() - interval '1 day', now() + interval '1 year', encode('\x30821A'::bytea, 'base64'));

  -- === Révocation par la liste ============================================
  perform public.import_gie_revocation_list(
    'VALIDATION', 'CN=AC LABO', now() - interval '1 day', now() + interval '30 days',
    array['SERIE-R'], encode('\x3082CC'::bytea, 'base64'));

  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert not v_sel.retenu, 'Un certificat nommé par la liste ne peut pas être retenu.';
  assert v_sel.motif like '%liste de révocation%',
    format('Le motif doit nommer la liste, obtenu « %s ».', v_sel.motif);

  -- === Révocation apprise HORS liste ======================================
  --
  -- ETS-DT-001 § 6.2.2 : le message de service 4000 porte le nouveau
  -- certificat, et peut donc nous apprendre une révocation que la liste
  -- courante ne nomme pas encore. C'est pour ce cas que le fait vit dans sa
  -- propre table, et non dans un drapeau porté par le certificat.
  perform public.import_gie_revocation_list(
    'VALIDATION', 'CN=AC LABO', now(), now() + interval '30 days',
    array[]::text[], encode('\x3082DD'::bytea, 'base64'));

  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert v_sel.retenu, 'La liste la plus récente ne nomme plus ce certificat.';

  perform public.revoquer_certificat_hors_liste(v_cert.id, 'message_service', '4000');

  select * into v_sel from app.certificat_chiffrement_actif(v_bal);
  assert not v_sel.retenu,
    'Une révocation apprise par un message de service doit écarter le certificat.';
  assert v_sel.motif like '%hors liste%',
    format('Le motif doit distinguer les deux chemins, obtenu « %s ».', v_sel.motif);
  assert v_sel.revocation_source like 'message de service%',
    'La source du verdict doit dire par quoi la révocation a été apprise.';

  -- Le certificat lui-même n'a pas bougé.
  assert (select fingerprint from public.gie_certificates where id = v_cert.id) = 'EMPREINTE-R',
    'Consigner une révocation ne modifie pas le certificat.';

end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le journal conserve ce sur quoi l'envoi a reposé.
--
-- Sans cela, la vérification s'arrête au laboratoire : rien ne permettrait, sur
-- un envoi réel, de rapprocher le certificat affiché de celui qui a servi.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b7000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'b7000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'b7000000-0000-0000-0000-000000000003';
  v_bal constant text := '01348@348.01.rss.fr';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_env  record;
  v_sel  record;
  v_try  public.transmissions;
  r      record;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  perform public.import_gie_certificate(
    'autorite', 'VALIDATION', '', 'CN=AC LABO', 'AC01', 'EMPREINTE-AC',
    now() - interval '1 year', now() + interval '5 years', encode('\x3082AC'::bytea, 'base64'));
  perform public.import_gie_certificate(
    'destinataire', 'VALIDATION', v_bal, 'CN=' || v_bal, 'SERIE-J', 'EMPREINTE-J',
    now() - interval '1 day', now() + interval '1 year', encode('\x30821B'::bytea, 'base64'));
  perform public.import_gie_revocation_list(
    'VALIDATION', 'CN=AC LABO', now() - interval '1 day', now() + interval '30 days',
    array[]::text[], encode('\x3082CC'::bytea, 'base64'));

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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T37-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T37-0001', 'transport', 'brouillon',
    'Journal du certificat', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-737', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  select * into v_env from public.b2_smtp_envelope(c_bat);
  select * into v_sel from app.certificat_chiffrement_actif(v_env.recipient_address);
  assert v_sel.retenu, format('Le certificat devrait être retenu : %s', v_sel.motif);

  -- L'adresse que l'enveloppe calcule est celle du certificat : les deux
  -- viennent du fichier, elles ne peuvent pas diverger.
  assert v_env.recipient_address = v_bal,
    format('L''enveloppe désigne %s, le certificat porte %s.', v_env.recipient_address, v_bal);

  v_try := public.record_transmission_attempt(
    c_bat, 'manuel', 'accepte', 'export', '', '', 'cle-37', v_env.subject, '', '{}'::jsonb,
    v_sel.fingerprint, v_sel.serial, v_sel.bal, 'conforme', v_sel.revocation_source);

  -- === Les cinq valeurs demandées sont là =================================
  assert v_try.certificate_fingerprint = v_sel.fingerprint,
    'Le journal conserve l''empreinte du certificat employé.';
  assert v_try.certificate_serial = v_sel.serial,
    'Le journal conserve son numéro de série.';
  assert v_try.recipient_bal = v_bal,
    'Le journal conserve la boîte destinataire.';
  assert v_try.certificate_validation = 'conforme',
    'Le journal conserve le verdict de validation au moment de l''envoi.';
  assert v_try.revocation_source like 'liste de révocation%',
    format('Le journal conserve ce sur quoi la révocation a été jugée, obtenu « %s ».',
           v_try.revocation_source);

  -- === LE BOUT EN BOUT : affiché = employé ================================
  select * into r from public.gie_campaign_readiness() where requirement like 'Certificat%';
  assert r.detail like '%' || v_try.certificate_fingerprint || '%',
    format('L''empreinte affichée et celle du journal doivent coïncider. Écran : « %s ». Journal : « %s ».',
           r.detail, v_try.certificate_fingerprint);
  assert r.detail like '%' || v_try.certificate_serial || '%',
    'Le numéro de série affiché et celui du journal doivent coïncider.';

  -- L'immuabilité du journal est déjà éprouvée, au bon niveau, par la suite 23 :
  -- la redire ici sous le rôle `authenticated` ne prouverait que le privilège.
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Certificats et révocations sont des faits.
--
-- Ce bloc ne prend PAS le rôle `authenticated` : celui-ci n'a que le select sur
-- ces tables et se heurterait au privilège avant d'atteindre le déclencheur. Ce
-- qui est éprouvé ici est la barrière du dessous, celle qui tient même quand le
-- privilège est accordé.
-- ---------------------------------------------------------------------------
begin;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_bal  constant text := '01348@348.01.rss.fr';
  v_cert public.gie_certificates;
  v_rev  public.gie_certificate_revocations;
begin
  v_cert := public.import_gie_certificate(
    'destinataire', 'VALIDATION', v_bal, 'CN=' || v_bal, 'SERIE-F', 'EMPREINTE-F',
    now() - interval '1 day', now() + interval '1 year', encode('\x3082FF'::bytea, 'base64'));

  assert test.raises(format($q$update public.gie_certificates
      set fingerprint = 'AUTRE' where id = '%s'$q$, v_cert.id), 'certificate_immutable'),
    'Un certificat enregistré ne se modifie pas : une rotation insère une ligne neuve.';
  assert test.raises(format($q$delete from public.gie_certificates where id = '%s'$q$, v_cert.id),
                     'certificate_indestructible'),
    'Un certificat enregistré ne se supprime pas.';

  v_rev := public.revoquer_certificat_hors_liste(v_cert.id, 'manuelle', 'essai');
  assert test.raises(format($q$delete from public.gie_certificate_revocations
      where id = '%s'$q$, v_rev.id), 'certificate_indestructible'),
    'Une révocation constatée ne s''efface pas.';

  -- Le certificat n'a pas bougé pour autant.
  assert (select fingerprint from public.gie_certificates where id = v_cert.id) = 'EMPREINTE-F',
    'Consigner une révocation ne modifie pas le certificat.';
end
$$;

rollback;

\echo '   ok'
