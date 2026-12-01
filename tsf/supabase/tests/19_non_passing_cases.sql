\echo '-- 19 : les trois cas non passants du cahier de test échouent, et le disent'

-- ---------------------------------------------------------------------------
-- Le CNDA n'attend AUCUN FLUX pour ces trois cas, mais il attend la copie
-- d'écran du message d'erreur. Chaque assertion vérifie donc deux choses : que
-- le contrôle se déclenche, et qu'il porte un code exploitable par l'interface.
--
-- La contre-épreuve compte autant que l'épreuve : un contrôle de chaînage trop
-- large ferait échouer les cas 15, 16, 19 et 22, qui sont passants. Ils sont
-- donc rejoués ici pour prouver qu'ils ne se déclenchent pas.
-- ---------------------------------------------------------------------------

begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_t1      constant uuid := 'e0000000-0000-0000-0000-000000000001';
  c_t2      constant uuid := 'e0000000-0000-0000-0000-000000000002';
  c_invoice constant uuid := 'e2000000-0000-0000-0000-000000000001';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-002-FG';
  select id into v_drv  from public.drivers limit 1;

  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver, shared_transport_refused
  ) values (
    c_invoice, v_comp, 'F-CNDA-NP01', 'transport', 'brouillon',
    'Cas non passant', 0, date '2025-07-01', 'fx1', 65, 'partielle', false
  );

  -- =========================================================================
  -- CAS NP 01 — deux trajets du 01/07/2025 qui ne s'enchaînent pas.
  -- =========================================================================
  --
  -- Trajet 1 : Bourgoin-Jallieu (38053) -> Valence (26362), 10 h 00 - 11 h 16.
  -- Trajet 2 : Grenoble (38185)         -> Bourgoin (38053), 17 h 00 - 18 h 07.
  --
  -- Le patient est déposé à Valence et repris à Grenoble le même jour, sans
  -- que rien n'explique comment il s'y est rendu.
  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at,
    departure_at, arrival_at, direction, origin_insee, destination_insee,
    distance_km, driver_id, vehicle_id, passenger_count
  ) values
    (c_t1, v_comp, v_pat, 'taxi', 'termine', 'Bourgoin-Jallieu', 'Valence',
     timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
     timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
     timestamp '2025-07-01 11:16' at time zone 'Europe/Paris',
     'aller', '38053', '26362', 125, v_drv, v_car, 1),
    (c_t2, v_comp, v_pat, 'taxi', 'termine', 'Grenoble', 'Bourgoin-Jallieu',
     timestamp '2025-07-01 17:00' at time zone 'Europe/Paris',
     timestamp '2025-07-01 17:00' at time zone 'Europe/Paris',
     timestamp '2025-07-01 18:07' at time zone 'Europe/Paris',
     'retour', '38185', '38053', 68, v_drv, v_car, 1);

  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_invoice, c_t1, v_comp, 1, 'brouillon'),
         (c_invoice, c_t2, v_comp, 2, 'brouillon');

  assert exists (select 1 from public.b2_invoice_readiness(c_invoice)
                  where code = 'transport.chain_broken'),
    'CAS NP 01 : le chaînage rompu du 01/07 n''est pas détecté, un flux partirait.';

  -- Le message doit être lisible : c'est lui qui est capturé en copie d'écran.
  assert exists (select 1 from public.b2_invoice_readiness(c_invoice)
                  where code = 'transport.chain_broken'
                    and message like '%01/07/2025%'
                    and message like '%26362%'),
    'CAS NP 01 : le message doit nommer la journée et la commune où le patient a été déposé.';

  -- =========================================================================
  -- CONTRE-ÉPREUVE — le cas 15, passant, s'enchaîne le même jour.
  -- =========================================================================
  --
  -- Bourgoin -> Valence à 10 h, puis Valence -> Bourgoin à 20 h. Un contrôle
  -- trop large ferait échouer ce cas, qui doit passer.
  update public.transport_jobs
     set origin_insee = '26362', destination_insee = '38053',
         departure_at = timestamp '2025-07-01 20:00' at time zone 'Europe/Paris',
         arrival_at   = timestamp '2025-07-01 21:21' at time zone 'Europe/Paris'
   where id = c_t2;

  assert not exists (select 1 from public.b2_invoice_readiness(c_invoice)
                      where code = 'transport.chain_broken'),
    'CONTRE-ÉPREUVE : le cas 15 s''enchaîne correctement et ne doit pas être refusé.';

  -- =========================================================================
  -- CONTRE-ÉPREUVE — les cas 19 et 22 répètent le même trajet, d'une semaine
  -- sur l'autre. La contrainte ne vaut que DANS la journée.
  -- =========================================================================
  update public.transport_jobs
     set origin_insee = '38185', destination_insee = '38053',
         departure_at = timestamp '2025-07-08 20:00' at time zone 'Europe/Paris',
         arrival_at   = timestamp '2025-07-08 21:21' at time zone 'Europe/Paris'
   where id = c_t2;
  update public.transport_jobs
     set origin_insee = '38185', destination_insee = '38053'
   where id = c_t1;

  assert not exists (select 1 from public.b2_invoice_readiness(c_invoice)
                      where code = 'transport.chain_broken'),
    'CONTRE-ÉPREUVE : deux trajets identiques à une semaine d''intervalle sont passants.';

  -- =========================================================================
  -- CAS NP 03 — partage refusé et deux patients transportés.
  -- =========================================================================
  --
  -- Le refus du partage n'est enregistrable qu'avec le paiement direct : c'est
  -- l'invariant du cas NP 02, éprouvé plus bas hors de ce bloc.
  update public.invoices
     set shared_transport_refused = true, advance_waiver = 'aucune',
         direct_payment = true
   where id = c_invoice;
  update public.transport_jobs set passenger_count = 2 where id = c_t1;

  assert exists (select 1 from public.b2_invoice_readiness(c_invoice)
                  where code = 'transport.shared_refusal_conflict'),
    'CAS NP 03 : on ne refuse pas le transport partagé en transportant deux patients.';

  update public.transport_jobs set passenger_count = 1 where id = c_t1;
  assert not exists (select 1 from public.b2_invoice_readiness(c_invoice)
                      where code = 'transport.shared_refusal_conflict'),
    'CONTRE-ÉPREUVE : un seul patient et partage refusé est la situation des cas 17 à 20.';

  -- =========================================================================
  -- Les anomalies sont BLOQUANTES, et non de simples avertissements.
  -- =========================================================================
  update public.transport_jobs set passenger_count = 2 where id = c_t1;
  update public.transport_jobs
     set origin_insee = '38053', destination_insee = '26362',
         departure_at = timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
         arrival_at   = timestamp '2025-07-01 11:16' at time zone 'Europe/Paris'
   where id = c_t1;
  update public.transport_jobs
     set origin_insee = '38185', destination_insee = '38053',
         departure_at = timestamp '2025-07-01 17:00' at time zone 'Europe/Paris',
         arrival_at   = timestamp '2025-07-01 18:07' at time zone 'Europe/Paris'
   where id = c_t2;

  assert not exists (
    select 1 from public.b2_invoice_readiness(c_invoice)
     where code in ('transport.chain_broken', 'transport.shared_refusal_conflict')
       and severity <> 'error'),
    'Les contrôles des cas non passants doivent être bloquants, pas de simples avertissements.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- CAS NP 02 — l'état lui-même est irrecevable, et le dit.
--
-- Refuser le transport partagé fait tomber le tiers payant : la facture ne peut
-- pas être enregistrée autrement qu'en paiement direct. Ce n'est donc pas un
-- contrôle de complétude — l'état n'existe jamais en base — mais un invariant.
--
-- Ce qui manquait n'était pas le refus, c'était sa LISIBILITÉ : une violation
-- de contrainte remonte « new row for relation "invoices" violates check
-- constraint … », impossible à joindre à un dossier de conformité. Le trigger
-- pose un `hint` que l'application traduit.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_invoice constant uuid := 'e2000000-0000-0000-0000-000000000002';
  v_comp uuid;
begin
  select id into v_comp from public.companies limit 1;

  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver,
    shared_transport_refused, direct_payment
  ) values (
    c_invoice, v_comp, 'F-CNDA-NP02', 'transport', 'brouillon',
    'Cas non passant NP 02', 0, date '2025-07-01', 'fx1', 65, 'aucune',
    true, true
  );

  -- « TP AMO SEUL » avec refus du partage : c'est exactement le cas NP 02.
  assert test.raises(format($q$
    update public.invoices set advance_waiver = 'partielle' where id = '%s'
  $q$, c_invoice), 'shared_refusal_excludes_third_party'),
    'CAS NP 02 : le tiers payant a pu être accordé malgré le refus du transport partagé.';

  -- La dispense TOTALE est refusée pour la même raison.
  assert test.raises(format($q$
    update public.invoices set advance_waiver = 'totale' where id = '%s'
  $q$, c_invoice), 'shared_refusal_excludes_third_party'),
    'CAS NP 02 : la dispense totale a pu être accordée malgré le refus du transport partagé.';

  -- Et le paiement direct décoché aussi : le formulaire lie les deux.
  assert test.raises(format($q$
    update public.invoices set direct_payment = false where id = '%s'
  $q$, c_invoice), 'shared_refusal_excludes_third_party'),
    'CAS NP 02 : le paiement direct a pu être décoché malgré le refus du transport partagé.';

  -- CONTRE-ÉPREUVE : sans refus du partage, le tiers payant reste possible.
  -- C'est la situation des cas 01 à 16 et 21 à 23, tous passants.
  update public.invoices
     set shared_transport_refused = false, advance_waiver = 'partielle'
   where id = c_invoice;
  assert (select advance_waiver from public.invoices where id = c_invoice) = 'partielle',
    'CONTRE-ÉPREUVE : sans refus du partage, le tiers payant doit rester accordable.';
end
$$;

reset role;
rollback;

\echo '   ok'
