-- =============================================================================
-- 20260829160100_signature_engine
-- Recueil des signatures, attestation par transport, et alignement du contrôle
-- de complétude sur le contrat de B2_BACKEND_CONTRACT.md.
-- Rollback : supabase/rollback/20260829160100_signature_engine.sql
--
-- Le contrat impose une collection ordonnée de problèmes portant `code`,
-- `sourceModule`, `sourceID`, `fieldKey`, `message` et `severity`. La fonction
-- précédente n'exposait ni code stable ni sévérité : son type de retour change,
-- ce qui impose un DROP. Aucune donnée n'est touchée.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Recueil d'un tracé de signature.
--
-- SECURITY DEFINER, comme register_invoice_document() et pour la même raison :
-- le chemin de stockage est CONSTRUIT côté serveur, jamais reçu du client. Un
-- chemin choisi par l'appelant permettrait d'écrire hors du préfixe de sa
-- société, que la policy Storage utilisera comme unique frontière.
-- ---------------------------------------------------------------------------
create or replace function public.register_signature_asset(
  p_kind      public.signature_asset_kind,
  p_sha256    text,
  p_byte_size bigint
)
returns public.signature_assets
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_row     public.signature_assets;
  v_digest  text := lower(coalesce(p_sha256, ''));
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if v_digest !~ '^[0-9a-f]{64}$' then
    raise exception 'a SHA-256 digest is required'
      using errcode = '22023', hint = 'invalid_digest';
  end if;

  -- Le même tracé recueilli deux fois ne crée pas deux actifs : l'empreinte
  -- suffit à l'identifier, et rejouer après un échec réseau doit être sans
  -- conséquence.
  select * into v_row
  from public.signature_assets a
  where a.company_id = v_company and a.kind = p_kind and a.sha256 = v_digest;

  if found then
    return v_row;
  end if;

  insert into public.signature_assets (company_id, kind, storage_path, sha256, byte_size)
  values (v_company, p_kind,
          v_company::text || '/signatures/' || p_kind::text || '/' || v_digest || '.png',
          v_digest, p_byte_size)
  returning * into v_row;

  return v_row;
end
$$;

revoke all on function public.register_signature_asset(public.signature_asset_kind, text, bigint) from public, anon;
grant execute on function public.register_signature_asset(public.signature_asset_kind, text, bigint) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Attestation de fin de transport.
--
-- Une seule ligne par transport, rejouable. Le refus du transport partagé est
-- recueilli ici parce que c'est là que l'assuré le déclare, et non au moment de
-- facturer.
-- ---------------------------------------------------------------------------
create or replace function public.attest_transport(
  p_transport_job_id  uuid,
  p_place             text,
  p_attested_on       date    default current_date,
  p_signature_asset_id uuid   default null,
  p_signature_impossible boolean default false,
  p_shared_transport_refused boolean default false
)
returns public.transport_attestations
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_job     public.transport_jobs;
  v_row     public.transport_attestations;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  -- La RLS borne déjà ce SELECT : un transport d'une autre société est
  -- simplement introuvable.
  select * into v_job from public.transport_jobs j where j.id = p_transport_job_id;
  if not found then
    raise exception 'transport not found'
      using errcode = 'P0002', hint = 'transport_not_found';
  end if;

  if p_signature_impossible and p_signature_asset_id is not null then
    raise exception 'a signature and an impossibility to sign are exclusive'
      using errcode = '23514', hint = 'signature_exclusive';
  end if;

  insert into public.transport_attestations (
    transport_job_id, company_id, place, attested_on, signature_asset_id,
    signature_impossible, shared_transport_refused
  )
  values (
    p_transport_job_id, v_job.company_id, btrim(coalesce(p_place, '')), p_attested_on,
    p_signature_asset_id, p_signature_impossible, p_shared_transport_refused
  )
  on conflict (transport_job_id) do update
    set place                    = excluded.place,
        attested_on              = excluded.attested_on,
        signature_asset_id       = excluded.signature_asset_id,
        signature_impossible     = excluded.signature_impossible,
        shared_transport_refused = excluded.shared_transport_refused
  returning * into v_row;

  return v_row;
end
$$;

revoke all on function public.attest_transport(uuid, text, date, uuid, boolean, boolean) from public, anon;
grant execute on function public.attest_transport(uuid, text, date, uuid, boolean, boolean) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Signature manuelle du transporteur, propre à une facture.
--
-- Elle n'est JAMAIS déduite de `companies.signature_storage_path` : ce cachet
-- permanent sert l'en-tête de l'annexe, pas l'engagement porté par une facture
-- donnée. Confondre les deux reviendrait à signer d'avance tout ce que la
-- société émettra.
-- ---------------------------------------------------------------------------
create or replace function public.sign_invoice_as_carrier(
  p_invoice_id         uuid,
  p_signature_asset_id uuid,
  p_place              text default null,
  p_signed_at          timestamptz default now()
)
returns public.invoices
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_invoice public.invoices;
  v_asset   public.signature_assets;
  v_place   text;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;
  if v_invoice.validated_at is not null then
    raise exception 'a validated invoice is immutable'
      using errcode = '23514', hint = 'invoice_frozen';
  end if;

  select * into v_asset from public.signature_assets a where a.id = p_signature_asset_id;
  if not found then
    raise exception 'signature asset not found'
      using errcode = 'P0002', hint = 'signature_not_found';
  end if;
  if v_asset.kind <> 'signature_transporteur' then
    raise exception 'this asset is not a carrier signature'
      using errcode = '23514', hint = 'wrong_signature_kind';
  end if;

  v_place := nullif(btrim(coalesce(p_place, v_invoice.signed_city, '')), '');
  if v_place is null then
    select nullif(btrim(c.signature_city), '') into v_place
    from public.companies c where c.id = v_invoice.company_id;
  end if;
  if v_place is null then
    raise exception 'a signature city is required'
      using errcode = '22023', hint = 'missing_signature_city';
  end if;

  update public.invoices i
     set company_signature_asset_id = p_signature_asset_id,
         company_signed_at          = coalesce(p_signed_at, now()),
         signed_city                = v_place,
         signed_on                  = coalesce(i.signed_on, (coalesce(p_signed_at, now()))::date)
   where i.id = p_invoice_id
  returning * into v_invoice;

  return v_invoice;
end
$$;

revoke all on function public.sign_invoice_as_carrier(uuid, uuid, text, timestamptz) from public, anon;
grant execute on function public.sign_invoice_as_carrier(uuid, uuid, text, timestamptz) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Contrôle de complétude, aligné sur B2_BACKEND_CONTRACT.md.
--
-- `code` est un identifiant stable et traduisible ; `field_key` est une clé
-- métier, jamais un nom de contrôle SwiftUI ; `severity` distingue ce qui
-- bloque de ce qui demande confirmation. Aucune valeur métier n'est renvoyée :
-- ce résultat peut être affiché et tracé sans exposer de NIR.
-- ---------------------------------------------------------------------------
drop function if exists public.b2_invoice_readiness(uuid);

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

-- ---------------------------------------------------------------------------
-- Validation : seules les erreurs bloquent, les avertissements passent.
-- ---------------------------------------------------------------------------
create or replace function public.validate_invoice(
  p_invoice_id  uuid,
  p_signed_city text default null,
  p_signed_on   date default null
)
returns public.invoices
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_invoice public.invoices;
  v_errors  integer;
  v_first   text;
  v_city    text;
  v_on      date;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_invoice
  from public.invoices i
  where i.id = p_invoice_id and i.company_id = v_company;

  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_invoice.validated_at is not null then
    return v_invoice;
  end if;

  if v_invoice.status not in ('brouillon', 'a_facturer') then
    raise exception 'only a draft invoice can be validated'
      using errcode = '23514', hint = 'invoice_not_validatable';
  end if;

  v_city := nullif(btrim(coalesce(p_signed_city, v_invoice.signed_city, '')), '');
  if v_city is null then
    select nullif(btrim(c.signature_city), '') into v_city
    from public.companies c where c.id = v_company;
  end if;
  if v_city is null then
    raise exception 'a signature city is required'
      using errcode = '22023', hint = 'missing_signature_city';
  end if;
  v_on := coalesce(p_signed_on, v_invoice.signed_on, current_date);

  select count(*), min(r.code) into v_errors, v_first
  from public.b2_invoice_readiness(p_invoice_id) r
  where r.severity = 'error';

  if v_errors > 0 then
    raise exception 'invoice is incomplete (% blocking issue(s), first: %)', v_errors, v_first
      using errcode = '23514', hint = 'invoice_incomplete';
  end if;

  update public.invoices i
     set signed_city  = v_city,
         signed_on    = v_on,
         validated_at = now(),
         status       = 'a_facturer'
   where i.id = p_invoice_id
  returning * into v_invoice;

  insert into public.b2_invoice_snapshots (invoice_id, company_id, payload)
  values (p_invoice_id, v_company, public.b2_invoice_payload(p_invoice_id));

  return v_invoice;
end
$$;

revoke all on function public.validate_invoice(uuid, text, date) from public, anon;
grant execute on function public.validate_invoice(uuid, text, date) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Instantané : signatures, attestations et version du modèle.
--
-- Les EMPREINTES des actifs de signature entrent dans l'instantané, jamais leur
-- chemin ni une URL — `B2_BACKEND_CONTRACT.md` l'exige, et une URL signée
-- expire de toute façon, ce qui rendrait l'instantané non régénérable.
--
-- `template_sha256` fige le modèle AcroForm qui devra produire le document. Un
-- instantané est immuable : s'il ne portait pas cette empreinte, on ne saurait
-- plus, des années après, sur quel modèle la facture a été rendue.
-- ---------------------------------------------------------------------------
create or replace function public.b2_invoice_payload(p_invoice_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  -- Empreinte du modèle canonique déclarée par ACROFORM_FIELD_MAP.md. Le moteur
  -- de rendu refusera tout fichier dont l'empreinte diffère.
  c_template constant text := '81ca9ad768cab7e89397511a60127aada684404caebfa44933b32cb40153f916';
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
    'template_sha256', c_template,
    'generated_at', now(),
    'company', (
      select to_jsonb(x) from (
        select c.id, c.name, c.siret, c.address, c.postal_code, c.city,
               c.am_number, c.signature_city, c.b2_settings,
               c.b2_agreement_number, c.b2_test_mode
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
               ) v) as vehicle,
               -- Attestation de fin de transport : empreinte de la signature,
               -- jamais son tracé ni son chemin.
               (select to_jsonb(a) from (
                  select at.place, at.attested_on, at.signature_impossible,
                         at.shared_transport_refused,
                         (select sa.sha256 from public.signature_assets sa
                           where sa.id = at.signature_asset_id) as signature_sha256
                  from public.transport_attestations at
                  where at.transport_job_id = j.id
               ) a) as attestation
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
      'copy', v_invoice.invoice_copy,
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
      'local_supplement_detail', v_invoice.local_supplement_detail
    ),
    -- Deux blocs de signature distincts, comme sur le formulaire.
    'company_signature', jsonb_build_object(
      'place', v_invoice.signed_city,
      'signed_on', v_invoice.signed_on,
      'signed_at', v_invoice.company_signed_at,
      'signature_sha256', (
        select sa.sha256 from public.signature_assets sa
        where sa.id = v_invoice.company_signature_asset_id
      )
    ),
    'insured_attestation', jsonb_build_object(
      'place', v_invoice.attestation_city,
      'attested_on', v_invoice.attestation_on,
      'signature_impossible', v_invoice.signature_impossible,
      'signature_sha256', (
        select sa.sha256 from public.signature_assets sa
        where sa.id = v_invoice.insured_signature_asset_id
      )
    )
  ) into v_payload;

  return v_payload;
end
$$;

comment on function public.b2_invoice_payload(uuid) is
  'Instantané métier complet. Contient NIR et données de santé : ne jamais journaliser. Les signatures n''y figurent que par leur empreinte.';

revoke all on function public.b2_invoice_payload(uuid) from public, anon;
grant execute on function public.b2_invoice_payload(uuid) to authenticated, service_role;
