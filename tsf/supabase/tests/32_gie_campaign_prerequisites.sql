\echo '-- 32 : prérequis de la campagne GIE, sans aucune valeur fictive'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Ce lot ne chiffre rien : il fait la place. Le risque d'un tel travail est
-- qu'une valeur plausible s'y glisse « en attendant » — un identifiant, un
-- certificat fabriqué — et passe ensuite les contrôles sans se distinguer d'une
-- vraie.
--
-- Les assertions ci-dessous vérifient donc autant ce qui est présent que ce qui
-- doit rester ABSENT.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp public.companies;
  r      record;
  v_n    integer;
begin
  select * into v_comp from public.companies limit 1;

  -- === « Non attribué » est une valeur, pas un oubli ======================
  assert v_comp.gie_encryption_software_id = '',
    format('L''identifiant de chiffrement ne doit pas être renseigné : le GIE ne l''a pas attribué. Obtenu « %s ».',
           v_comp.gie_encryption_software_id);

  -- === L'annuaire est cité, pas deviné ====================================
  assert (select count(*) from public.gie_directory_endpoints) = 4,
    'Quatre points d''accès : certificat et révocation, en validation et en production.';
  assert not exists (select 1 from public.gie_directory_endpoints where btrim(source) = ''),
    'Chaque point d''accès doit porter le paragraphe qui le donne.';
  assert (select count(*) from public.gie_directory_endpoints
           where source like 'ETS-DT-001%' or source like 'VALID-PTV-001%') = 4,
    'Les sources doivent citer ETS-DT-001 ou VALID-PTV-001, et rien d''autre.';

  -- Le gabarit porte l'emplacement de la boîte, il ne la nomme pas.
  assert (select dn_template from public.gie_directory_endpoints
           where id = 'validation_certificat') like '%{bal}%',
    'Le gabarit du certificat doit laisser la place de la boîte, sans en fixer une.';
  assert not exists (
    select 1 from public.gie_directory_endpoints where dn_template like '%@%'),
    'Aucune adresse de boîte ne doit être écrite dans un gabarit.';

  -- La distinction validation / production est faite, et les autorités
  -- diffèrent : AC-FACTURATION-TEST d'un côté, AC-FACTURATION de l'autre.
  assert (select dn_template from public.gie_directory_endpoints
           where id = 'validation_revocation') like '%AC-FACTURATION-TEST%',
    'La validation passe par l''autorité de test.';
  assert (select dn_template from public.gie_directory_endpoints
           where id = 'production_revocation') not like '%TEST%',
    'La production ne passe pas par l''autorité de test.';

  -- === Les magasins sont vides, et c'est voulu ============================
  assert (select count(*) from public.gie_certificates) = 0,
    'Aucun certificat ne doit être fabriqué en attendant : il ferait passer les vérifications sur une matière fausse.';
  assert (select count(*) from public.gie_revocation_lists) = 0,
    'Aucune liste de révocation inventée.';

  -- === Les six vérifications sont déclarées, aucune n'est écrite ==========
  assert (select count(*) from public.certificate_check_rules) = 6,
    format('Les six vérifications d''ETS-DT-001 § 6.2.4 doivent être déclarées, %s trouvée(s).',
           (select count(*) from public.certificate_check_rules));
  assert (select count(*) from public.certificate_check_rules where implemented) = 0,
    'Aucune vérification n''est implémentée : le module de chiffrement n''existe pas.';
  assert (select count(*) from public.certificate_check_rules where not blocks_send) = 0,
    'Les six vérifications se font AVANT de chiffrer : toutes bloquent l''envoi.';
  assert not exists (select 1 from public.certificate_check_rules where source not like 'ETS-DT-001%'),
    'Chaque vérification cite le paragraphe qui l''impose.';

  -- === L'enveloppe porte l'identifiant, vide tant qu'il l'est =============
  --
  -- Le client SMTP n'a ainsi qu'une source à interroger, et l'en-tête
  -- X-SV_CHIFFREMENT est omis plutôt que renseigné d'une valeur creuse.
  assert exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'companies'
      and column_name = 'gie_encryption_software_id'),
    'L''identifiant de chiffrement doit exister au référentiel.';

  -- === L'état de préparation se lit, prérequis par prérequis ==============
  select count(*) into v_n from public.gie_campaign_readiness();
  assert v_n >= 8,
    format('L''état de préparation doit couvrir tous les prérequis, %s ligne(s) rendue(s).', v_n);

  select * into r from public.gie_campaign_readiness()
   where requirement like 'Identifiant%';
  assert not r.ready, 'L''identifiant n''est pas attribué : le prérequis n''est pas rempli.';
  assert r.unblocked_by like '%GIE%',
    'Ce prérequis ne dépend que du GIE, et doit le dire.';

  select * into r from public.gie_campaign_readiness()
   where requirement like 'Points d%';
  assert r.ready, 'Les points d''accès sont acquis : ils sont dans les documents.';

  -- Ce qui ne dépend QUE de nous doit se distinguer de ce qui dépend du GIE :
  -- c'est toute l'utilité de cette fonction avant d'appeler le Centre de
  -- Service.
  select * into r from public.gie_campaign_readiness()
   where requirement like 'Module de chiffrement%';
  assert not r.ready, 'Le module de chiffrement est absent.';
  assert r.unblocked_by like '%Ne dépend d%aucun élément du GIE%',
    format('Le module de chiffrement ne dépend du GIE que pour être ÉPROUVÉ, pas pour être écrit. Obtenu « %s ».',
           r.unblocked_by);
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Aucun envoi réel ne part sans identifiant attribué.
--
-- Le précédent existe côté transport : `ENCAPSULATION_NON_CONFIRMEE` bloque
-- déjà l'envoi avec un motif lisible plutôt que de partir sur une hypothèse.
-- La même discipline vaut ici, et pour la même raison : sans elle, un
-- identifiant plausible finirait par être saisi un soir de campagne.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'b1000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'b1000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'b1000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_env  record;
  v_try  public.transmissions;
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
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T32-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T32-0001', 'transport', 'brouillon',
    'Identifiant de chiffrement', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-732', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  select * into v_env from public.b2_smtp_envelope(c_bat);

  -- Sujet correct, flux chiffré, identifiant absent : l'envoi réel est refusé.
  -- (Le flux en clair de la recette CNDA en est dispensé : voir le test 43.)
  assert test.raises(format($q$select public.record_transmission_attempt(
      '%s', 'smtp_cnda', 'accepte', 'x', '', '', 'cle-32-a', '%s',
      p_certificate_fingerprint => 'empreinte-32')$q$, c_bat, v_env.subject),
    'encryption_id_unassigned'),
    'Un envoi SMTP chiffré doit être refusé tant que le GIE n''a pas attribué l''identifiant de chiffrement.';

  -- L'export manuel n'est pas concerné : il ne construit aucun message SMTP.
  v_try := public.record_transmission_attempt(
    c_bat, 'manuel', 'accepte', 'export', '', '', 'cle-32-manuel', v_env.subject);
  assert v_try.status = 'accepte',
    'L''export manuel reste possible : il ne porte pas d''en-tête SMTP à renseigner.';

  -- Un identifiant mal formé n'entre pas au référentiel.
  assert test.raises(format($q$update public.companies
      set gie_encryption_software_id = 'identifiant avec espaces' where id = '%s'$q$, v_comp)),
    'Un identifiant de chiffrement mal formé doit être refusé.';
end
$$;

reset role;
rollback;

\echo '   ok'
