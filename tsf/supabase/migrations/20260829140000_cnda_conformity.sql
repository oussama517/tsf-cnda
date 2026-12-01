-- =============================================================================
-- 20260829140000_cnda_conformity
-- Mise en conformité avec le paquet CNDA « Facturation B2 Nouvelle Convention
-- Taxis » v03.00.00 : traçabilité du barème, règles des cas non passants,
-- champs manquants relevés dans le cahier de test et le volet technique.
-- Rollback : supabase/rollback/20260829140000_cnda_conformity.sql
--
-- Migration ADDITIVE. Analyse complète : CLAUDE_HANDOFF/CNDA_CONFORMITY.md.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- companies — identification auprès du CNDA.
-- ---------------------------------------------------------------------------
alter table public.companies
  add column if not exists b2_agreement_number text    not null default '',
  add column if not exists b2_test_mode        boolean not null default true;

do $$
begin
  -- Volet technique § 1.2.4 : type 6, positions 61 à 72, donc douze caractères.
  if not exists (select 1 from pg_constraint where conname = 'companies_b2_agreement_shape') then
    alter table public.companies
      add constraint companies_b2_agreement_shape
      check (b2_agreement_number = '' or length(b2_agreement_number) <= 12);
  end if;
end
$$;

comment on column public.companies.b2_agreement_number is
  'Numéro d''agrément CNDA, type 6 position 61-72. TESTCNDA0100 en test à distance, jamais en production.';
comment on column public.companies.b2_test_mode is
  'Vrai tant que le logiciel n''est pas agréé. Par défaut à vrai : émettre en production par inadvertance est le risque, pas l''inverse.';

-- ---------------------------------------------------------------------------
-- patients — adresse postale et rang de naissance.
-- Le cahier de test v02.01.00 ajoute explicitement « coordonnées bénéficiaires
-- (nom, prénom, adresse postale) » ; la ville seule ne suffit plus.
-- ---------------------------------------------------------------------------
alter table public.patients
  add column if not exists address     text     not null default '',
  add column if not exists postal_code text     not null default '',
  add column if not exists birth_rank  smallint;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'patients_postal_code_shape') then
    alter table public.patients
      add constraint patients_postal_code_shape
      check (postal_code = '' or postal_code ~ '^[0-9]{5}$');
  end if;
  -- Le rang de naissance distingue les naissances multiples d'un même jour.
  if not exists (select 1 from pg_constraint where conname = 'patients_birth_rank_range') then
    alter table public.patients
      add constraint patients_birth_rank_range
      check (birth_rank is null or birth_rank between 1 and 9);
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- vehicles — l'ADS porte sa commune, son département et sa caisse.
--
-- Ce n'est pas de la décoration : le mémento du cahier de test montre que le
-- tarif kilométrique dépend du DÉPARTEMENT d'ADS, et que le seuil de trajet
-- seul comme les suppléments forfaitaires dépendent de la CAISSE de l'ADS.
-- Sans ces trois colonnes, aucun barème ne peut être résolu correctement.
-- ---------------------------------------------------------------------------
alter table public.vehicles
  add column if not exists ads_insee           text not null default '',
  add column if not exists ads_department      text not null default '',
  add column if not exists ads_local_organisme text not null default '';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'vehicles_ads_codes_shape') then
    alter table public.vehicles
      add constraint vehicles_ads_codes_shape
      check (
        (ads_insee = '' or ads_insee ~ '^([0-9]{2}|2[AB])[0-9]{3}$')
        and (ads_department = '' or ads_department ~ '^([0-9]{2,3}|2[AB])$')
        and (ads_local_organisme = '' or ads_local_organisme ~ '^[0-9]{3}$')
      );
  end if;
end
$$;

comment on column public.vehicles.ads_local_organisme is
  'Code caisse de l''organisme local d''AM dont dépend l''ADS. Détermine le seuil de trajet seul et les suppléments forfaitaires.';

-- ---------------------------------------------------------------------------
-- transport_jobs — le supplément forfaitaire est un CODE, pas un montant.
--
-- Le cahier de test attend « N° supplément forfaitaire » valant 01, 02, 03 ou
-- « N ». Le montant se déduit du barème de la caisse : le saisir à la main
-- autoriserait une valeur ne figurant dans aucun barème.
-- `local_supplement_cents` est conservé — il porte le montant résolu, figé au
-- moment de la facturation.
-- ---------------------------------------------------------------------------
alter table public.transport_jobs
  add column if not exists local_supplement_code text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_local_supplement_code_shape') then
    alter table public.transport_jobs
      add constraint transport_jobs_local_supplement_code_shape
      check (local_supplement_code is null or local_supplement_code in ('01', '02', '03'));
  end if;
  -- Un montant sans code viendrait de nulle part ; un code sans montant n'est
  -- pas encore résolu, ce qui est un état de brouillon légitime.
  if not exists (select 1 from pg_constraint where conname = 'transport_jobs_local_supplement_needs_code') then
    alter table public.transport_jobs
      add constraint transport_jobs_local_supplement_needs_code
      check (local_supplement_cents = 0 or local_supplement_code is not null);
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- invoices — détail des suppléments locaux, et la règle du cas NP 02.
-- ---------------------------------------------------------------------------
alter table public.invoices
  add column if not exists local_supplement_detail text not null default '';

do $$
begin
  -- Cas non passant NP 02. Le formulaire l'énonce mot pour mot : « L'assuré(e)
  -- refuse le transport partagé et paie directement le transporteur SANS
  -- dispense d'avance de frais ». Refuser le partage et bénéficier du tiers
  -- payant est contradictoire, et le CNDA attend que le logiciel le refuse.
  if not exists (select 1 from pg_constraint where conname = 'invoices_shared_refusal_excludes_advance_waiver') then
    alter table public.invoices
      add constraint invoices_shared_refusal_excludes_advance_waiver
      check (
        not shared_transport_refused
        or (advance_waiver = 'aucune' and direct_payment)
      );
  end if;
end
$$;

comment on column public.invoices.local_supplement_detail is
  'Zone « Détail des suppléments locaux » du formulaire, présente sur la page principale et sur l''annexe.';

-- ---------------------------------------------------------------------------
-- noemie_returns — distinguer les deux références de retour.
-- Volet technique § 1.3 : RSP 531 pour les paiements, 900 pour les rejets et
-- signalements. Les confondre empêche de router un retour vers le bon
-- traitement.
-- ---------------------------------------------------------------------------
alter table public.noemie_returns
  add column if not exists reference text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'noemie_returns_reference_shape') then
    alter table public.noemie_returns
      add constraint noemie_returns_reference_shape
      check (reference is null or reference in ('531', '900'));
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- Immuabilité des données de barème historisées.
--
-- EXIGENCE DE CONFORMITÉ, cahier de test § 2.7 « Sécurisation des données de
-- facturation » : « Historique sur 27 mois · impossibilité de modifier les
-- données historisées ».
--
-- Une ligne dont la date d'effet est atteinte a servi, ou peut avoir servi, à
-- tarifer une facture. Elle devient donc en lecture seule, à une exception
-- près : sa date de fin peut être posée UNE fois, puisque c'est ainsi qu'un
-- avenant ferme le barème précédent. La déplacer ensuite réécrirait l'histoire.
--
-- Une ligne à venir reste librement corrigeable : elle n'a encore rien tarifé.
-- ---------------------------------------------------------------------------
create or replace function app.guard_historised_tariff()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_skip text[] := array['effective_to', 'updated_at'];
begin
  if tg_op = 'DELETE' then
    if old.effective_from <= current_date then
      raise exception 'a tariff that has taken effect cannot be deleted'
        using errcode = '23514', hint = 'tariff_historised';
    end if;
    return old;
  end if;

  if old.effective_from > current_date then
    return new;                   -- barème à venir : encore corrigeable
  end if;

  if (to_jsonb(old) - v_skip) is distinct from (to_jsonb(new) - v_skip) then
    raise exception 'a tariff that has taken effect is read-only'
      using errcode = '23514', hint = 'tariff_historised';
  end if;

  -- La date de fin se pose une fois, elle ne se déplace pas.
  if old.effective_to is not null and new.effective_to is distinct from old.effective_to then
    raise exception 'the end date of a historised tariff cannot be moved'
      using errcode = '23514', hint = 'tariff_historised';
  end if;

  return new;
end
$$;

comment on function app.guard_historised_tariff() is
  'Rend en lecture seule un barème dont la date d''effet est atteinte. Exigence CNDA § 2.7.';

drop trigger if exists company_tariffs_guard_historised on public.company_tariffs;
create trigger company_tariffs_guard_historised
  before update or delete on public.company_tariffs
  for each row execute function app.guard_historised_tariff();

-- ---------------------------------------------------------------------------
-- Lots : la fenêtre de 90 jours du serveur Frontal.
--
-- Volet technique § 2.1 : « Le serveur Frontal n'accepte pas les lots dont la
-- date de création est antérieure à plus de 90 jours par rapport à leur date de
-- transmission. » Sans ce contrôle, le lot part et se fait rejeter en bloc, ce
-- que l'utilisateur ne découvre que par un message de service.
-- ---------------------------------------------------------------------------
create or replace function public.set_transmission_batch_status(
  p_batch_id uuid,
  p_status   public.batch_status
)
returns public.transmission_batches
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch   public.transmission_batches;
  v_allowed public.batch_status[];
begin
  select * into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  if v_batch.status = p_status then
    return v_batch;               -- idempotent
  end if;

  v_allowed := case v_batch.status
    when 'prepare' then array['envoye']
    when 'envoye'  then array['accepte', 'rejete']
    else array[]::text[]          -- accepte et rejete sont terminaux
  end::public.batch_status[];

  if not (p_status = any (v_allowed)) then
    raise exception 'invalid batch transition % -> %', v_batch.status, p_status
      using errcode = '23514', hint = 'invalid_batch_transition';
  end if;

  if p_status = 'envoye'
     and v_batch.prepared_at < now() - interval '90 days' then
    raise exception 'a batch older than 90 days is refused by the CNDA frontal server'
      using errcode = '23514', hint = 'batch_too_old';
  end if;

  update public.transmission_batches b
     set status  = p_status,
         sent_at = coalesce(b.sent_at, case when p_status = 'envoye' then now() end)
   where b.id = p_batch_id
  returning * into v_batch;

  return v_batch;
end
$$;

revoke all on function public.set_transmission_batch_status(uuid, public.batch_status) from public, anon;
grant execute on function public.set_transmission_batch_status(uuid, public.batch_status) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Contrôle de complétude : la règle du cas NP 03.
--
-- Elle ne peut pas être une contrainte : `shared_transport_refused` est porté
-- par la facture et `passenger_count` par le transport. C'est donc au contrôle
-- de complétude de la faire respecter, ce qui a l'avantage de désigner le
-- transport fautif.
-- ---------------------------------------------------------------------------
create or replace function public.b2_invoice_readiness(p_invoice_id uuid)
returns table (
  field_path  text,
  source_kind text,
  source_id   uuid,
  message     text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_invoice      public.invoices;
  v_company      public.companies;
  v_patient      public.patients;
  v_insured      public.insureds;
  v_prescription public.prescriptions;
  v_prescriber   public.prescribers;
  v_ids          uuid[];
  v_job          public.transport_jobs;
  v_vehicle      public.vehicles;
  v_line_count   integer;
  v_nir          text;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_invoice.kind = 'libre' then
    return;
  end if;

  select * into v_company from public.companies c where c.id = v_invoice.company_id;

  if coalesce(btrim(v_company.am_number), '') = '' then
    return query select 'company.am_number', 'company', v_company.id,
      'Numéro AM de l''entreprise absent';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);
  if cardinality(v_ids) = 0 then
    return query select 'invoice.transports', 'invoice', v_invoice.id,
      'Aucun transport rattaché à la facture';
    return;
  end if;

  for v_job in
    select * from public.transport_jobs j
    where j.id = any (v_ids) order by j.scheduled_at
  loop
    if v_job.departure_at is null then
      return query select 'transport.departure_at', 'transport', v_job.id,
        'Heure réelle de départ absente';
    end if;
    if v_job.arrival_at is null then
      return query select 'transport.arrival_at', 'transport', v_job.id,
        'Heure d''arrivée absente';
    end if;
    if v_job.direction is null then
      return query select 'transport.direction', 'transport', v_job.id,
        'Sens du trajet (aller ou retour) non précisé';
    end if;
    if v_job.origin_insee is null or v_job.destination_insee is null then
      return query select 'transport.insee', 'transport', v_job.id,
        'Code INSEE de départ ou d''arrivée absent';
    end if;
    if v_job.distance_km is null then
      return query select 'transport.distance_km', 'transport', v_job.id,
        'Distance parcourue non renseignée';
    end if;
    if v_job.driver_id is null then
      return query select 'transport.driver_id', 'transport', v_job.id,
        'Conducteur non affecté';
    end if;

    -- Cas non passant NP 03 : on ne peut pas refuser le transport partagé et
    -- transporter plusieurs patients.
    if v_invoice.shared_transport_refused and v_job.passenger_count > 1 then
      return query select 'transport.passenger_count', 'transport', v_job.id,
        'Le transport partagé est refusé : un seul patient est admis sur ce trajet';
    end if;

    if v_job.vehicle_id is null then
      return query select 'transport.vehicle_id', 'transport', v_job.id,
        'Véhicule non affecté';
    else
      select * into v_vehicle from public.vehicles v where v.id = v_job.vehicle_id;
      if coalesce(btrim(v_vehicle.ads_number), '') = '' then
        return query select 'vehicle.ads_number', 'vehicle', v_vehicle.id,
          'Numéro ADS du véhicule absent';
      end if;
      -- Sans la caisse de l'ADS, ni le seuil de trajet seul ni les suppléments
      -- forfaitaires ne peuvent être résolus dans le bon barème.
      if coalesce(btrim(v_vehicle.ads_local_organisme), '') = '' then
        return query select 'vehicle.ads_local_organisme', 'vehicle', v_vehicle.id,
          'Organisme local d''AM de l''ADS absent : le barème applicable est indéterminé';
      end if;
    end if;
  end loop;

  select p.* into v_patient
  from public.patients p
  join public.transport_jobs j on j.patient_id = p.id
  where j.id = v_ids[1];

  if v_patient.id is null then
    return query select 'invoice.patient', 'invoice', v_invoice.id,
      'Bénéficiaire introuvable pour ce transport';
  else
    if v_patient.birth_date is null then
      return query select 'patient.birth_date', 'patient', v_patient.id,
        'Date de naissance du bénéficiaire absente';
    end if;

    if v_patient.insured_id is null then
      v_nir := v_patient.nir;
      if v_nir is null then
        return query select 'patient.nir', 'patient', v_patient.id,
          'Numéro d''immatriculation du bénéficiaire absent';
      end if;
    else
      select * into v_insured from public.insureds s where s.id = v_patient.insured_id;
      if v_insured.nir is null then
        return query select 'insured.nir', 'insured', v_insured.id,
          'Numéro d''immatriculation de l''assuré absent';
      end if;
    end if;

    if v_patient.third_party_accident and v_patient.third_party_accident_on is null then
      return query select 'patient.third_party_accident_on', 'patient', v_patient.id,
        'Date de l''accident causé par un tiers absente';
    end if;
  end if;

  select * into v_prescription
  from public.prescriptions pr
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;

  if v_prescription.id is null then
    return query select 'invoice.prescription', 'invoice', v_invoice.id,
      'Aucune prescription rattachée aux transports facturés';
  else
    if v_prescription.prescriber_id is null then
      return query select 'prescription.prescriber_id', 'prescription', v_prescription.id,
        'Prescripteur non identifié';
    else
      select * into v_prescriber
      from public.prescribers pb where pb.id = v_prescription.prescriber_id;
      if coalesce(btrim(v_prescriber.am_number), '') = ''
         and coalesce(btrim(v_prescriber.rpps), '') = '' then
        return query select 'prescriber.identifier', 'prescriber', v_prescriber.id,
          'Le prescripteur n''a ni numéro AM ni RPPS';
      end if;
    end if;
    if v_prescription.coverage_rate is null then
      return query select 'prescription.coverage_rate', 'prescription', v_prescription.id,
        'Taux de prise en charge absent';
    end if;
  end if;

  select count(*) into v_line_count
  from public.invoice_lines l where l.invoice_id = p_invoice_id;

  if v_line_count = 0 then
    return query select 'invoice.lines', 'invoice', v_invoice.id,
      'Aucune ligne de tarification';
  end if;

  if v_invoice.forfait_kind is null then
    return query select 'invoice.forfait_kind', 'invoice', v_invoice.id,
      'Type de forfait (FX1 ou FX2) non choisi';
  end if;

  if not v_invoice.signature_impossible
     and coalesce(btrim(v_invoice.insured_signature_path), '') = '' then
    return query select 'invoice.insured_signature_path', 'invoice', v_invoice.id,
      'Signature de l''assuré absente et impossibilité de signer non cochée';
  end if;

  return;
end
$$;

revoke all on function public.b2_invoice_readiness(uuid) from public, anon;
grant execute on function public.b2_invoice_readiness(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Instantané : les champs ajoutés doivent y figurer.
--
-- Un instantané incomplet ne permettrait pas de régénérer la facture à
-- l'identique — le critère d'acceptation le plus dur de la passation. Toute
-- colonne imprimée sur le 606b doit donc entrer ici en même temps qu'elle
-- entre dans le schéma.
-- ---------------------------------------------------------------------------
create or replace function public.b2_invoice_payload(p_invoice_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_invoice public.invoices;
  v_ids     uuid[];
  v_payload jsonb;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);

  select jsonb_build_object(
    'form_version', '606b-09/2025',
    'generated_at', now(),
    'company', (
      select to_jsonb(x) from (
        select c.id, c.name, c.siret, c.address, c.postal_code, c.city,
               c.am_number, c.signature_city, c.b2_settings,
               c.b2_agreement_number, c.b2_test_mode,
               c.stamp_storage_path, c.signature_storage_path
        from public.companies c where c.id = v_invoice.company_id
      ) x
    ),
    'beneficiary', (
      select to_jsonb(x) from (
        select p.id, p.first_name, p.last_name, p.birth_name, p.nir, p.birth_date,
               p.birth_rank, p.address, p.postal_code, p.city,
               p.payment_center, p.mutual_section,
               p.third_party_accident, p.third_party_accident_on
        from public.patients p
        join public.transport_jobs j on j.patient_id = p.id
        where j.id = v_ids[1]
      ) x
    ),
    'insured', (
      select to_jsonb(x) from (
        select s.id, s.first_name, s.last_name, s.birth_name, s.nir, s.birth_date
        from public.insureds s
        join public.patients p on p.insured_id = s.id
        join public.transport_jobs j on j.patient_id = p.id
        where j.id = v_ids[1]
      ) x
    ),
    'prescription', (
      select to_jsonb(x) from (
        select pr.id, pr.number, pr.issued_on, pr.valid_until, pr.online_number,
               pr.fund, pr.mutual, pr.exemption_code, pr.coverage_rate, pr.pec_payload,
               (select to_jsonb(y) from (
                  select pb.id, pb.first_name, pb.last_name, pb.am_number, pb.rpps,
                         pb.structure_name, pb.structure_identifier, pb.structure_identifier_kind
                  from public.prescribers pb where pb.id = pr.prescriber_id
               ) y) as prescriber
        from public.prescriptions pr
        where pr.transport_job_id = any (v_ids)
        order by pr.issued_on desc
        limit 1
      ) x
    ),
    'transports', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.leg_position)
      from (
        select coalesce(t.leg_position, 1) as leg_position,
               j.id, j.transport_type, j.status, j.direction,
               j.origin_address, j.destination_address,
               j.origin_insee, j.destination_insee,
               j.origin_finess, j.destination_finess,
               j.departure_at, j.arrival_at, j.distance_km,
               j.surcharge_kind, j.passenger_count, j.is_solo_long_distance,
               j.shared_discount_percent, j.empty_leg_hospitalisation,
               j.km_rate_cents, j.local_supplement_code, j.local_supplement_cents,
               j.toll_badge_number, j.toll_cents, j.is_tpmr,
               (select to_jsonb(d) from (
                  select dr.id, dr.first_name, dr.last_name, dr.licence_number
                  from public.drivers dr where dr.id = j.driver_id
               ) d) as driver,
               (select to_jsonb(v) from (
                  select ve.id, ve.registration, ve.ads_number, ve.is_tpmr,
                         ve.ads_insee, ve.ads_department, ve.ads_local_organisme
                  from public.vehicles ve where ve.id = j.vehicle_id
               ) v) as vehicle
        from public.transport_jobs j
        left join public.invoice_transports t
               on t.transport_job_id = j.id and t.invoice_id = p_invoice_id
        where j.id = any (v_ids)
      ) x
    ), '[]'::jsonb),
    'lines', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.code)
      from (
        select l.code, l.base_cents, l.organisme_cents, l.insured_cents
        from public.invoice_lines l where l.invoice_id = p_invoice_id
      ) x
    ), '[]'::jsonb),
    'totals', (
      select jsonb_build_object(
        'base_cents',      coalesce(sum(l.base_cents), 0),
        'organisme_cents', coalesce(sum(l.organisme_cents), 0),
        'insured_cents',   coalesce(sum(l.insured_cents), 0)
      )
      from public.invoice_lines l where l.invoice_id = p_invoice_id
    ),
    'invoice', jsonb_build_object(
      'id', v_invoice.id,
      'number', v_invoice.number,
      'kind', v_invoice.kind,
      'title', v_invoice.title,
      'issued_on', v_invoice.issued_on,
      'amount_cents', v_invoice.amount_cents,
      'trip_count', v_invoice.trip_count,
      'has_annex', v_invoice.has_annex,
      'annex_sheet_count', v_invoice.annex_sheet_count,
      'forfait_kind', v_invoice.forfait_kind,
      'coverage_rate', v_invoice.coverage_rate,
      'advance_waiver', v_invoice.advance_waiver,
      'direct_payment', v_invoice.direct_payment,
      'shared_transport_refused', v_invoice.shared_transport_refused,
      'subrogation', v_invoice.subrogation,
      'local_supplement_detail', v_invoice.local_supplement_detail,
      'signed_city', v_invoice.signed_city,
      'signed_on', v_invoice.signed_on,
      'signature_impossible', v_invoice.signature_impossible,
      'insured_signature_path', v_invoice.insured_signature_path
    )
  ) into v_payload;

  return v_payload;
end
$$;

comment on function public.b2_invoice_payload(uuid) is
  'Instantané métier complet d''une facture. Contient des données de santé : ne jamais journaliser.';

revoke all on function public.b2_invoice_payload(uuid) from public, anon;
grant execute on function public.b2_invoice_payload(uuid) to authenticated, service_role;
