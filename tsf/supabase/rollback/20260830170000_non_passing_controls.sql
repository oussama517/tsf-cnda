-- =============================================================================
-- Rollback de 20260830170000_non_passing_controls.
--
-- Le cas NP 01 repasse et produit un flux que le CNDA rejettera ; le cas NP 02
-- redevient muet — la contrainte de 20260829140000 le refuse toujours, mais
-- sous une forme illisible.
-- =============================================================================

drop trigger if exists invoices_guard_shared_refusal on public.invoices;
drop function if exists app.guard_shared_refusal();

create or replace function public.b2_invoice_readiness(p_invoice_id uuid)
returns table (
  code          text,
  source_module text,
  source_id     uuid,
  field_key     text,
  message       text,
  severity      text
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
  v_att          public.transport_attestations;
  v_line_count   integer;
  v_refused      integer;
  v_total        integer;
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
    return query select 'company.am_number_missing', 'company', v_company.id,
      'company.am_number', 'Numéro AM de l''entreprise absent', 'error';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);
  if cardinality(v_ids) = 0 then
    return query select 'invoice.no_transport', 'invoice', v_invoice.id,
      'invoice.transports', 'Aucun transport rattaché à la facture', 'error';
    return;
  end if;

  -- Le cahier des charges consolidé plafonne une facture à 36 trajets, un par
  -- enregistrement 4U.
  if cardinality(v_ids) > 36 then
    return query select 'invoice.too_many_transports', 'invoice', v_invoice.id,
      'invoice.transports', 'Une facture ne peut porter plus de 36 trajets', 'error';
  end if;

  for v_job in
    select * from public.transport_jobs j
    where j.id = any (v_ids) order by j.scheduled_at
  loop
    if v_job.departure_at is null then
      return query select 'transport.departure_missing', 'transport', v_job.id,
        'transport.departure_at', 'Heure réelle de départ absente', 'error';
    end if;
    if v_job.arrival_at is null then
      return query select 'transport.arrival_missing', 'transport', v_job.id,
        'transport.arrival_at', 'Heure d''arrivée absente', 'error';
    end if;
    if v_job.direction is null then
      return query select 'transport.direction_missing', 'transport', v_job.id,
        'transport.direction', 'Sens du trajet (aller ou retour) non précisé', 'error';
    end if;
    if v_job.origin_insee is null or v_job.destination_insee is null then
      return query select 'transport.insee_missing', 'transport', v_job.id,
        'transport.insee', 'Code INSEE de départ ou d''arrivée absent', 'error';
    end if;
    if v_job.distance_km is null then
      return query select 'transport.distance_missing', 'transport', v_job.id,
        'transport.distance_km', 'Distance parcourue non renseignée', 'error';
    end if;
    if v_job.driver_id is null then
      return query select 'transport.driver_missing', 'transport', v_job.id,
        'transport.driver_id', 'Conducteur non affecté', 'error';
    end if;

    if v_invoice.shared_transport_refused and v_job.passenger_count > 1 then
      return query select 'transport.shared_refusal_conflict', 'transport', v_job.id,
        'transport.passenger_count',
        'Le transport partagé est refusé : un seul patient est admis sur ce trajet', 'error';
    end if;

    if v_job.vehicle_id is null then
      return query select 'transport.vehicle_missing', 'transport', v_job.id,
        'transport.vehicle_id', 'Véhicule non affecté', 'error';
    else
      select * into v_vehicle from public.vehicles v where v.id = v_job.vehicle_id;
      if coalesce(btrim(v_vehicle.ads_number), '') = '' then
        return query select 'vehicle.ads_missing', 'vehicle', v_vehicle.id,
          'vehicle.ads_number', 'Numéro ADS du véhicule absent', 'error';
      end if;
      if coalesce(btrim(v_vehicle.ads_local_organisme), '') = '' then
        return query select 'vehicle.ads_organisme_missing', 'vehicle', v_vehicle.id,
          'vehicle.ads_local_organisme',
          'Organisme local d''AM de l''ADS absent : le barème applicable est indéterminé', 'error';
      end if;
    end if;

    -- ÉCART N° 1 : l'attestation est recueillie à la fin de CHAQUE transport.
    select * into v_att
    from public.transport_attestations a where a.transport_job_id = v_job.id;

    if not found then
      return query select 'transport.attestation_missing', 'transport', v_job.id,
        'transport.attestation',
        'Attestation de fin de transport non recueillie', 'error';
    else
      if v_att.attested_on is null or coalesce(btrim(v_att.place), '') = '' then
        return query select 'transport.attestation_incomplete', 'transport', v_job.id,
          'transport.attestation_place',
          'Lieu ou date de l''attestation de fin de transport absent', 'error';
      end if;
      if not v_att.signature_impossible and v_att.signature_asset_id is null then
        return query select 'transport.attestation_unsigned', 'transport', v_job.id,
          'transport.attestation_signature',
          'Attestation ni signée ni marquée comme impossible à signer', 'error';
      end if;
    end if;
  end loop;

  -- ÉCART N° 4 : le refus du transport partagé est déclaré par trajet, et le
  -- cahier des charges consolidé impose de scinder une série qui mêle trajets
  -- acceptés et refusés. La facture doit donc être homogène.
  select count(*) filter (where a.shared_transport_refused), count(*)
    into v_refused, v_total
  from public.transport_attestations a
  where a.transport_job_id = any (v_ids);

  if v_refused > 0 and v_refused < v_total then
    return query select 'invoice.mixed_shared_refusal', 'invoice', v_invoice.id,
      'invoice.shared_transport_refused',
      'Certains trajets refusent le transport partagé et d''autres non : scindez la facture', 'error';
  elsif v_total > 0 and (v_refused = v_total) <> v_invoice.shared_transport_refused then
    return query select 'invoice.shared_refusal_mismatch', 'invoice', v_invoice.id,
      'invoice.shared_transport_refused',
      'Le refus du transport partagé de la facture ne correspond pas à celui des trajets', 'error';
  end if;

  select p.* into v_patient
  from public.patients p
  join public.transport_jobs j on j.patient_id = p.id
  where j.id = v_ids[1];

  if v_patient.id is null then
    return query select 'invoice.patient_missing', 'invoice', v_invoice.id,
      'invoice.patient', 'Bénéficiaire introuvable pour ce transport', 'error';
  else
    if v_patient.birth_date is null then
      return query select 'patient.birth_date_missing', 'patient', v_patient.id,
        'patient.birth_date', 'Date de naissance du bénéficiaire absente', 'error';
    end if;

    if v_patient.insured_id is null then
      if v_patient.nir is null then
        return query select 'patient.nir_missing', 'patient', v_patient.id,
          'patient.nir', 'Numéro d''immatriculation du bénéficiaire absent', 'error';
      end if;
    else
      select * into v_insured from public.insureds s where s.id = v_patient.insured_id;
      if v_insured.nir is null then
        return query select 'insured.nir_missing', 'insured', v_insured.id,
          'insured.nir', 'Numéro d''immatriculation de l''assuré absent', 'error';
      end if;
    end if;

    if v_patient.third_party_accident and v_patient.third_party_accident_on is null then
      return query select 'patient.accident_date_missing', 'patient', v_patient.id,
        'patient.third_party_accident_on',
        'Date de l''accident causé par un tiers absente', 'error';
    end if;

    if coalesce(btrim(v_patient.address), '') = '' then
      return query select 'patient.address_missing', 'patient', v_patient.id,
        'patient.address',
        'Adresse postale du bénéficiaire absente', 'warning';
    end if;
  end if;

  select * into v_prescription
  from public.prescriptions pr
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;

  if v_prescription.id is null then
    return query select 'invoice.prescription_missing', 'invoice', v_invoice.id,
      'invoice.prescription', 'Aucune prescription rattachée aux transports facturés', 'error';
  else
    if v_prescription.prescriber_id is null then
      return query select 'prescription.prescriber_missing', 'prescription', v_prescription.id,
        'prescription.prescriber_id', 'Prescripteur non identifié', 'error';
    else
      select * into v_prescriber
      from public.prescribers pb where pb.id = v_prescription.prescriber_id;
      if coalesce(btrim(v_prescriber.am_number), '') = ''
         and coalesce(btrim(v_prescriber.rpps), '') = '' then
        return query select 'prescriber.identifier_missing', 'prescriber', v_prescriber.id,
          'prescriber.identifier', 'Le prescripteur n''a ni numéro AM ni RPPS', 'error';
      end if;
    end if;
    if v_prescription.coverage_rate is null then
      return query select 'prescription.coverage_rate_missing', 'prescription', v_prescription.id,
        'prescription.coverage_rate', 'Taux de prise en charge absent', 'error';
    end if;
  end if;

  select count(*) into v_line_count
  from public.invoice_lines l where l.invoice_id = p_invoice_id;

  if v_line_count = 0 then
    return query select 'invoice.no_pricing_line', 'invoice', v_invoice.id,
      'invoice.lines', 'Aucune ligne de tarification', 'error';
  end if;

  if v_invoice.forfait_kind is null then
    return query select 'invoice.forfait_missing', 'invoice', v_invoice.id,
      'invoice.forfait_kind', 'Type de forfait (FX1 ou FX2) non choisi', 'error';
  end if;

  -- ÉCART N° 2 : la signature du transporteur est manuelle et propre à cette
  -- facture. Le cachet permanent de la société ne la remplace pas.
  if v_invoice.company_signature_asset_id is null then
    return query select 'invoice.carrier_signature_missing', 'invoice', v_invoice.id,
      'invoice.company_signature',
      'Signature du transporteur non recueillie pour cette facture', 'error';
  end if;

  -- ÉCART N° 3 : le formulaire imprime deux « Fait à / Le ». Celui de
  -- l'attestation de l'assuré est distinct de celui de l'entreprise.
  if coalesce(btrim(v_invoice.attestation_city), '') = '' or v_invoice.attestation_on is null then
    return query select 'invoice.attestation_place_missing', 'invoice', v_invoice.id,
      'invoice.attestation_city',
      'Lieu ou date de l''attestation de l''assuré absent', 'error';
  end if;

  if not v_invoice.signature_impossible
     and v_invoice.insured_signature_asset_id is null
     and coalesce(btrim(v_invoice.insured_signature_path), '') = '' then
    return query select 'invoice.insured_signature_missing', 'invoice', v_invoice.id,
      'invoice.insured_signature',
      'Signature de l''assuré absente et impossibilité de signer non cochée', 'error';
  end if;

  return;
end
$$;

revoke all on function public.b2_invoice_readiness(uuid) from public, anon;
grant execute on function public.b2_invoice_readiness(uuid) to authenticated, service_role;
