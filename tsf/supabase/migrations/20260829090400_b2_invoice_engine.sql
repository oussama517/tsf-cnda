-- =============================================================================
-- 20260829090400_b2_invoice_engine
-- Moteur de facture B2 : agrégation des trajets, barème applicable, contrôle de
-- complétude, instantané figé et enregistrement du document produit.
-- Rollback : supabase/rollback/20260829090400_b2_invoice_engine.sql
--
-- Convention du dépôt reprise telle quelle : chaque fonction est REVOQUÉE de
-- `public` et `anon` avant d'être accordée. PostgreSQL accorde EXECUTE à PUBLIC
-- par défaut et Supabase place `anon` dans PUBLIC : sans ce retrait, un GRANT
-- n'enlève rien et la RPC reste appelable sans session.
--
-- SECURITY INVOKER par défaut. Deux exceptions, et leur raison :
--   * validate_invoice() et register_invoice_document() écrivent dans des
--     tables volontairement dépourvues de policy d'écriture. Elles sont
--     SECURITY DEFINER pour cela, et rétablissent le contrôle à la main : la
--     société vient de app.current_company_id(), jamais d'un paramètre, et la
--     facture visée doit lui appartenir. C'est le même schéma que
--     complete_registration().
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Trajets d'une facture.
--
-- `invoice_transports` est la source de vérité. La retombée sur
-- `invoices.transport_job_id` existe pour les factures créées avant cette
-- migration : elles restent lisibles et facturables sans reprise de données.
-- ---------------------------------------------------------------------------
create or replace function app.invoice_transport_ids(p_invoice_id uuid)
returns uuid[]
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select array_agg(t.transport_job_id order by t.leg_position)
       from public.invoice_transports t
      where t.invoice_id = p_invoice_id),
    (select case when i.transport_job_id is null then '{}'::uuid[]
                 else array[i.transport_job_id] end
       from public.invoices i where i.id = p_invoice_id),
    '{}'::uuid[]
  )
$$;

revoke all on function app.invoice_transport_ids(uuid) from public, anon;
grant execute on function app.invoice_transport_ids(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Agrégation des trajets d'une facture.
-- Remplace l'ensemble en une fois : appelée deux fois avec la même liste, elle
-- laisse la facture dans le même état.
-- ---------------------------------------------------------------------------
create or replace function public.set_invoice_transports(
  p_invoice_id       uuid,
  p_transport_job_ids uuid[]
)
returns public.invoices
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_invoice public.invoices;
  v_ids     uuid[] := coalesce(p_transport_job_ids, '{}'::uuid[]);
  v_count   integer;
  v_patients integer;
begin
  -- La RLS borne déjà ce SELECT à la société de l'appelant.
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;
  if v_invoice.validated_at is not null then
    raise exception 'a validated invoice is immutable'
      using errcode = '23514', hint = 'invoice_frozen';
  end if;
  if v_invoice.kind = 'libre' and cardinality(v_ids) > 0 then
    raise exception 'a free invoice carries no transport'
      using errcode = '23514', hint = 'free_invoice_has_no_transport';
  end if;

  select count(*) into v_count
  from public.transport_jobs j
  where j.id = any (v_ids) and j.company_id = v_invoice.company_id;

  if v_count <> cardinality(v_ids) then
    raise exception 'some transports do not belong to this company'
      using errcode = '23503', hint = 'transport_not_found';
  end if;

  -- Le 606b décrit UN bénéficiaire. Agréger les trajets de deux patients
  -- produirait un document non conforme, et la faute n'apparaîtrait qu'au rejet.
  select count(distinct j.patient_id) into v_patients
  from public.transport_jobs j where j.id = any (v_ids);

  if v_patients > 1 then
    raise exception 'an invoice covers a single beneficiary'
      using errcode = '23514', hint = 'multiple_beneficiaries';
  end if;

  delete from public.invoice_transports t
   where t.invoice_id = p_invoice_id
     and not (t.transport_job_id = any (v_ids));

  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  select p_invoice_id, x.id, v_invoice.company_id, x.ord, v_invoice.status
  from unnest(v_ids) with ordinality as x(id, ord)
  on conflict (invoice_id, transport_job_id) do update
    set leg_position = excluded.leg_position;

  -- `transport_job_id` reste renseigné avec le premier trajet : les lectures
  -- existantes, seed compris, continuent de fonctionner sans modification.
  update public.invoices i
     set transport_job_id = case when cardinality(v_ids) > 0 then v_ids[1] end
   where i.id = p_invoice_id
     and i.kind <> 'libre'
  returning * into v_invoice;

  if v_invoice.id is null then
    select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  end if;

  return v_invoice;
end
$$;

revoke all on function public.set_invoice_transports(uuid, uuid[]) from public, anon;
grant execute on function public.set_invoice_transports(uuid, uuid[]) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Barème applicable à une date.
-- Renvoie NULL si aucun barème n'est en vigueur : c'est un manque à signaler,
-- pas un montant nul à facturer.
-- ---------------------------------------------------------------------------
create or replace function public.effective_tariff(
  p_code public.invoice_line_code,
  p_on   date default current_date
)
returns integer
language sql
stable
security invoker
set search_path = ''
as $$
  select t.amount_cents
  from public.company_tariffs t
  where t.company_id = app.current_company_id()
    and t.code = p_code
    and t.effective_from <= p_on
    and (t.effective_to is null or t.effective_to > p_on)
  limit 1
$$;

comment on function public.effective_tariff(public.invoice_line_code, date) is
  'Montant conventionnel en vigueur à une date. La contrainte d''exclusion garantit qu''il n''y en a jamais deux.';

revoke all on function public.effective_tariff(public.invoice_line_code, date) from public, anon;
grant execute on function public.effective_tariff(public.invoice_line_code, date) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Contrôle de complétude.
--
-- Renvoie une ligne par donnée manquante, avec la fiche à ouvrir pour la
-- corriger. C'est ce qui permet à l'application de satisfaire le critère
-- « toute donnée manquante renvoie vers la fiche source concernée sans perdre
-- le brouillon » : rien n'est refusé en bloc, chaque manque est adressable.
--
-- Aucune valeur métier n'est renvoyée, seulement des noms de champs : ce
-- résultat peut être affiché et tracé sans exposer de NIR ni de donnée de santé.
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

  -- Une facture libre n'est pas un 606b : rien à contrôler.
  if v_invoice.kind = 'libre' then
    return;
  end if;

  select * into v_company from public.companies c where c.id = v_invoice.company_id;

  -- --- Entreprise de taxi -------------------------------------------------
  if coalesce(btrim(v_company.am_number), '') = '' then
    return query select 'company.am_number', 'company', v_company.id,
      'Numéro AM de l''entreprise absent';
  end if;

  -- --- Trajets ------------------------------------------------------------
  v_ids := app.invoice_transport_ids(p_invoice_id);
  if cardinality(v_ids) = 0 then
    return query select 'invoice.transports', 'invoice', v_invoice.id,
      'Aucun transport rattaché à la facture';
    return;                       -- sans trajet, le reste n'a pas de sens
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
    if v_job.vehicle_id is null then
      return query select 'transport.vehicle_id', 'transport', v_job.id,
        'Véhicule non affecté';
    else
      select * into v_vehicle from public.vehicles v where v.id = v_job.vehicle_id;
      if coalesce(btrim(v_vehicle.ads_number), '') = '' then
        return query select 'vehicle.ads_number', 'vehicle', v_vehicle.id,
          'Numéro ADS du véhicule absent';
      end if;
    end if;
  end loop;

  -- --- Bénéficiaire et assuré ---------------------------------------------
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

    -- Le NIR imprimé est celui de l'assuré s'il diffère du bénéficiaire.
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

  -- --- Prescription et prescripteur ---------------------------------------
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

  -- --- Tarification et attestation ----------------------------------------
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
-- Construction de l'instantané.
--
-- Le moteur PDF ne doit jamais aller chercher une donnée par lui-même : il rend
-- ce document et rien d'autre. C'est ce qui rend une facture régénérable à
-- l'identique des années plus tard, y compris après un changement d'adresse de
-- la société ou une révision du barème.
--
-- Contient NIR et données de droits : ne jamais journaliser le résultat.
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
               c.stamp_storage_path, c.signature_storage_path
        from public.companies c where c.id = v_invoice.company_id
      ) x
    ),
    'beneficiary', (
      select to_jsonb(x) from (
        select p.id, p.first_name, p.last_name, p.birth_name, p.nir, p.birth_date,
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
               j.km_rate_cents, j.local_supplement_cents,
               j.toll_badge_number, j.toll_cents, j.is_tpmr,
               (select to_jsonb(d) from (
                  select dr.id, dr.first_name, dr.last_name, dr.licence_number
                  from public.drivers dr where dr.id = j.driver_id
               ) d) as driver,
               (select to_jsonb(v) from (
                  select ve.id, ve.registration, ve.ads_number, ve.is_tpmr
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

-- ---------------------------------------------------------------------------
-- Validation : figement de l'instantané.
--
-- SECURITY DEFINER, parce que b2_invoice_snapshots n'a délibérément aucune
-- policy d'écriture. Le contrôle est rétabli ligne à ligne : la société vient
-- de app.current_company_id(), la facture doit lui appartenir, aucun paramètre
-- n'ouvre de porte.
--
-- Le numéro de facture n'est PAS réattribué ici : `invoices.number` est
-- obligatoire dès la création et déjà unique par société, attribué par
-- public.next_invoice_number(). Le renuméroter à la validation créerait deux
-- références pour une même facture.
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
  v_missing integer;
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
    return v_invoice;             -- idempotent : rejouer ne refige pas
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

  -- Le détail des manques est fourni par b2_invoice_readiness(), que le client
  -- appelle pour router l'utilisateur vers la fiche à compléter. L'exception ne
  -- cite qu'un nom de champ : jamais une valeur.
  select count(*), min(r.field_path) into v_missing, v_first
  from public.b2_invoice_readiness(p_invoice_id) r;

  if v_missing > 0 then
    raise exception 'invoice is incomplete (% missing field(s), first: %)', v_missing, v_first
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

comment on function public.validate_invoice(uuid, text, date) is
  'Fige une facture : contrôle de complétude, attestation, instantané immuable. Idempotente.';

revoke all on function public.validate_invoice(uuid, text, date) from public, anon;
grant execute on function public.validate_invoice(uuid, text, date) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Enregistrement du document produit.
--
-- SECURITY DEFINER pour la même raison que ci-dessus : invoice_documents n'a
-- pas de policy d'écriture, afin qu'un PDF ne puisse pas être déclaré sans que
-- la facture soit réellement validée.
--
-- Le chemin est imposé, non reçu : il commence par l'identifiant de la société,
-- ce qui permettra à la policy Storage d'isoler les sociétés sur le seul
-- préfixe, sans reprise des chemins existants.
-- ---------------------------------------------------------------------------
create or replace function public.register_invoice_document(
  p_invoice_id   uuid,
  p_kind         public.invoice_document_kind,
  p_sheet_number smallint,
  p_sha256       text,
  p_page_count   smallint,
  p_byte_size    bigint
)
returns public.invoice_documents
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_invoice public.invoices;
  v_path    text;
  v_row     public.invoice_documents;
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
  if v_invoice.validated_at is null then
    raise exception 'only a validated invoice carries a document'
      using errcode = '23514', hint = 'invoice_not_validated';
  end if;
  if lower(coalesce(p_sha256, '')) !~ '^[0-9a-f]{64}$' then
    raise exception 'a SHA-256 digest is required'
      using errcode = '22023', hint = 'invalid_digest';
  end if;

  v_path := v_company::text || '/invoices/' || v_invoice.number || '/'
            || p_kind::text || '-' || lpad(greatest(p_sheet_number, 1)::text, 2, '0') || '.pdf';

  insert into public.invoice_documents
    (invoice_id, company_id, kind, sheet_number, storage_path, sha256, page_count, byte_size)
  values
    (p_invoice_id, v_company, p_kind, greatest(p_sheet_number, 1), v_path,
     lower(p_sha256), p_page_count, p_byte_size)
  on conflict (invoice_id, kind, sheet_number) do update
    set storage_path = excluded.storage_path,
        sha256       = excluded.sha256,
        page_count   = excluded.page_count,
        byte_size    = excluded.byte_size
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.register_invoice_document is
  'Déclare le PDF produit et son empreinte. Le chemin est construit côté serveur, jamais reçu du client.';

revoke all on function public.register_invoice_document(uuid, public.invoice_document_kind, smallint, text, smallint, bigint)
  from public, anon;
grant execute on function public.register_invoice_document(uuid, public.invoice_document_kind, smallint, text, smallint, bigint)
  to authenticated, service_role;
