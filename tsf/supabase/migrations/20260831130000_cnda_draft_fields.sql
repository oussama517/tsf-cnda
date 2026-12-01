-- =============================================================================
-- 20260831130000_cnda_draft_fields
-- Le brouillon de saisie porte enfin tout ce que le cahier de test exige.
-- Rollback : supabase/rollback/20260831130000_cnda_draft_fields.sql
--
-- CINQ DONNÉES QUE LE PARCOURS NE POUVAIT PAS TRANSMETTRE
--
-- `upsert_b2_invoice_draft()` est le chemin par lequel une saisie devient une
-- facture. Cinq colonnes ajoutées depuis lui échappaient, si bien qu'aucune
-- saisie — de l'application comme d'ailleurs — ne pouvait les renseigner :
--
--   * `insurance_nature` — le cas 16 relève de la maternité, pas de la maladie ;
--   * `rights_proof_kind` — la nature de la pièce justificative du type 2 ;
--   * `local_supplement_codes` — les cas 11, 13, 14 et 16 en portent deux ;
--   * `grande_ville_eligible` — le cas 23 ;
--   * `health_fund_id`, `mutual_id`, `maternity_date` sur la prescription — la
--     caisse et la mutuelle décident de l'acheminement et de la part
--     complémentaire, et ce sont des références, pas les libellés d'affichage.
--
-- Sans elles, une bibliothèque de cas préremplis ne pourrait rien préremplir de
-- ce qui distingue justement les cas les uns des autres.
--
-- La fonction réapparaît en entier : `create or replace` l'exige. Le reste est
-- identique à 20260830100000.
-- =============================================================================

create or replace function public.upsert_b2_invoice_draft(p_payload jsonb)
returns public.invoices
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company    uuid := app.current_company_id();
  v_invoice_id uuid;
  v_invoice    public.invoices;
  v_patient    uuid;
  v_insured    uuid;
  v_presc      uuid;
  v_driver     uuid;
  v_vehicle    uuid;
  v_job        uuid;
  v_jobs       uuid[] := '{}';
  v_trip       jsonb;
  v_number     text;
  v_node       jsonb;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  -- Une facture figée ne se réécrit pas : la correction passe par une révision
  -- ou un avoir, jamais par une modification silencieuse du document validé.
  v_invoice_id := nullif(p_payload ->> 'invoice_id', '')::uuid;
  if v_invoice_id is not null then
    select * into v_invoice from public.invoices i
    where i.id = v_invoice_id and i.company_id = v_company;
    if found and v_invoice.validated_at is not null then
      raise exception 'a validated invoice cannot be redrafted'
        using errcode = '23514', hint = 'invoice_frozen';
    end if;
  end if;

  -- === Assuré, quand il diffère du bénéficiaire ============================
  v_node := p_payload -> 'insured';
  if v_node is not null and v_node <> 'null'::jsonb then
    v_insured := nullif(v_node ->> 'id', '')::uuid;
    if v_insured is null then
      insert into public.insureds (company_id, first_name, last_name, birth_name, nir, birth_date)
      values (v_company,
              coalesce(v_node ->> 'first_name', ''),
              coalesce(v_node ->> 'last_name', ''),
              coalesce(v_node ->> 'birth_name', ''),
              nullif(v_node ->> 'nir', ''),
              nullif(v_node ->> 'birth_date', '')::date)
      returning id into v_insured;
    else
      update public.insureds s
         set first_name = coalesce(v_node ->> 'first_name', s.first_name),
             last_name  = coalesce(v_node ->> 'last_name',  s.last_name),
             birth_name = coalesce(v_node ->> 'birth_name', s.birth_name),
             nir        = coalesce(nullif(v_node ->> 'nir', ''), s.nir),
             birth_date = coalesce(nullif(v_node ->> 'birth_date', '')::date, s.birth_date)
       where s.id = v_insured and s.company_id = v_company;
    end if;
  end if;

  -- === Bénéficiaire ========================================================
  v_node := p_payload -> 'beneficiary';
  v_patient := nullif(v_node ->> 'id', '')::uuid;
  if v_patient is null then
    raise exception 'the beneficiary is required'
      using errcode = '22023', hint = 'beneficiary_required';
  end if;

  -- Seuls les champs FOURNIS sont écrits : `coalesce(nullif(…))` garde la
  -- valeur en base quand le parcours n'a pas touché au champ. Écraser par une
  -- chaîne vide effacerait une donnée saisie ailleurs, dans la rubrique
  -- Patients par exemple.
  update public.patients p
     set birth_name           = coalesce(nullif(v_node ->> 'birth_name', ''), p.birth_name),
         nir                  = coalesce(nullif(v_node ->> 'nir', ''), p.nir),
         birth_date           = coalesce(nullif(v_node ->> 'birth_date', '')::date, p.birth_date),
         birth_rank           = coalesce((v_node ->> 'birth_rank')::smallint, p.birth_rank),
         address              = coalesce(nullif(v_node ->> 'address', ''), p.address),
         postal_code          = coalesce(nullif(v_node ->> 'postal_code', ''), p.postal_code),
         payment_center       = coalesce(nullif(v_node ->> 'payment_center', ''), p.payment_center),
         mutual_section       = coalesce(nullif(v_node ->> 'mutual_section', ''), p.mutual_section),
         am_grand_regime      = coalesce(nullif(v_node ->> 'am_grand_regime', ''), p.am_grand_regime),
         am_caisse            = coalesce(nullif(v_node ->> 'am_caisse', ''), p.am_caisse),
         am_centre            = coalesce(nullif(v_node ->> 'am_centre', ''), p.am_centre),
         -- Le cas 16 du cahier relève de la MATERNITÉ et non de la maladie :
         -- la nature d'assurance change la zone 77-78 du type 2, et rien ne
         -- permettait de la saisir depuis le parcours.
         insurance_nature     = coalesce(nullif(v_node ->> 'insurance_nature', ''), p.insurance_nature),
         rights_proof_kind    = coalesce(nullif(v_node ->> 'rights_proof_kind', ''), p.rights_proof_kind),
         third_party_accident = coalesce((v_node ->> 'third_party_accident')::boolean, p.third_party_accident),
         third_party_accident_on =
           case when (v_node ->> 'third_party_accident')::boolean is false then null
                else coalesce(nullif(v_node ->> 'third_party_accident_on', '')::date,
                              p.third_party_accident_on) end,
         insured_id           = coalesce(v_insured, p.insured_id)
   where p.id = v_patient and p.company_id = v_company;

  if not found then
    raise exception 'beneficiary not found'
      using errcode = 'P0002', hint = 'beneficiary_not_found';
  end if;

  -- === Prescripteur puis prescription ======================================
  v_node := p_payload -> 'prescriber';
  if v_node is not null and v_node <> 'null'::jsonb then
    v_presc := nullif(v_node ->> 'id', '')::uuid;
    -- Un prescripteur se reconnaît à son RPPS, unique par société. Sans cette
    -- recherche, chaque facture prescrite par le même médecin tenterait de le
    -- recréer et heurterait `prescribers_company_rpps_key`.
    if v_presc is null and coalesce(v_node ->> 'rpps', '') <> '' then
      select b.id into v_presc from public.prescribers b
      where b.company_id = v_company and b.rpps = (v_node ->> 'rpps');
    end if;
    if v_presc is null and coalesce(v_node ->> 'am_number', '') <> '' then
      select b.id into v_presc from public.prescribers b
      where b.company_id = v_company and b.am_number = (v_node ->> 'am_number')
      limit 1;
    end if;
    if v_presc is null then
      insert into public.prescribers (
        company_id, first_name, last_name, am_number, rpps,
        structure_name, structure_identifier, structure_identifier_kind)
      values (v_company,
              coalesce(v_node ->> 'first_name', ''),
              coalesce(v_node ->> 'last_name', ''),
              coalesce(v_node ->> 'am_number', ''),
              coalesce(v_node ->> 'rpps', ''),
              coalesce(v_node ->> 'structure_name', ''),
              coalesce(v_node ->> 'structure_identifier', ''),
              nullif(v_node ->> 'structure_identifier_kind', '')::public.structure_identifier_kind)
      returning id into v_presc;
    else
      update public.prescribers b
         set first_name                = coalesce(v_node ->> 'first_name', b.first_name),
             last_name                 = coalesce(v_node ->> 'last_name', b.last_name),
             am_number                 = coalesce(v_node ->> 'am_number', b.am_number),
             rpps                      = coalesce(v_node ->> 'rpps', b.rpps),
             structure_name            = coalesce(v_node ->> 'structure_name', b.structure_name),
             structure_identifier      = coalesce(v_node ->> 'structure_identifier', b.structure_identifier),
             structure_identifier_kind = coalesce(
                 nullif(v_node ->> 'structure_identifier_kind', '')::public.structure_identifier_kind,
                 b.structure_identifier_kind)
       where b.id = v_presc and b.company_id = v_company;
    end if;
  end if;

  -- === Conducteur et véhicule ==============================================
  -- Ils sont rattachés au TRAJET et non à la facture : rien ne dit que
  -- l'aller et le retour ont été assurés par la même voiture.
  v_node := p_payload -> 'driver';
  if v_node is not null and v_node <> 'null'::jsonb then
    v_driver := nullif(v_node ->> 'id', '')::uuid;
    if v_driver is null then
      insert into public.drivers (company_id, first_name, last_name, licence_number)
      values (v_company,
              coalesce(v_node ->> 'first_name', ''),
              coalesce(v_node ->> 'last_name', ''),
              coalesce(v_node ->> 'licence_number', ''))
      returning id into v_driver;
    end if;
  end if;

  v_node := p_payload -> 'vehicle';
  if v_node is not null and v_node <> 'null'::jsonb then
    v_vehicle := nullif(v_node ->> 'id', '')::uuid;
    if v_vehicle is null and coalesce(v_node ->> 'registration', '') <> '' then
      -- L'immatriculation est unique par société : réutiliser la voiture déjà
      -- connue évite un doublon à chaque facture.
      select v.id into v_vehicle from public.vehicles v
      where v.company_id = v_company and v.registration = (v_node ->> 'registration');
    end if;
    if v_vehicle is null then
      insert into public.vehicles (
        company_id, registration, ads_number, is_tpmr,
        ads_insee, ads_department, ads_local_organisme)
      values (v_company,
              coalesce(v_node ->> 'registration', ''),
              coalesce(v_node ->> 'ads_number', ''),
              coalesce((v_node ->> 'is_tpmr')::boolean, false),
              coalesce(v_node ->> 'ads_insee', ''),
              coalesce(v_node ->> 'ads_department', ''),
              coalesce(v_node ->> 'ads_local_organisme', ''))
      returning id into v_vehicle;
    else
      update public.vehicles v
         set ads_number          = coalesce(nullif(v_node ->> 'ads_number', ''), v.ads_number),
             is_tpmr             = coalesce((v_node ->> 'is_tpmr')::boolean, v.is_tpmr),
             ads_insee           = coalesce(nullif(v_node ->> 'ads_insee', ''), v.ads_insee),
             ads_department      = coalesce(nullif(v_node ->> 'ads_department', ''), v.ads_department),
             ads_local_organisme = coalesce(nullif(v_node ->> 'ads_local_organisme', ''),
                                            v.ads_local_organisme)
       where v.id = v_vehicle and v.company_id = v_company;
    end if;
  end if;

  -- === Trajets, dans l'ordre du payload ====================================
  for v_trip in select * from jsonb_array_elements(coalesce(p_payload -> 'transports', '[]'::jsonb))
  loop
    v_job := nullif(v_trip ->> 'id', '')::uuid;

    if v_job is null then
      insert into public.transport_jobs (
        company_id, patient_id, transport_type, status,
        origin_address, destination_address, scheduled_at)
      values (v_company, v_patient, 'taxi', 'termine',
              coalesce(v_trip ->> 'origin_address', ''),
              coalesce(v_trip ->> 'destination_address', ''),
              coalesce(nullif(v_trip ->> 'departure_at', '')::timestamptz, now()))
      returning id into v_job;
    end if;

    update public.transport_jobs j
       set patient_id                = v_patient,
           origin_address            = coalesce(nullif(v_trip ->> 'origin_address', ''), j.origin_address),
           destination_address       = coalesce(nullif(v_trip ->> 'destination_address', ''), j.destination_address),
           scheduled_at              = coalesce(nullif(v_trip ->> 'departure_at', '')::timestamptz, j.scheduled_at),
           departure_at              = coalesce(nullif(v_trip ->> 'departure_at', '')::timestamptz, j.departure_at),
           arrival_at                = coalesce(nullif(v_trip ->> 'arrival_at', '')::timestamptz, j.arrival_at),
           direction                 = coalesce(nullif(v_trip ->> 'direction', '')::public.transport_direction, j.direction),
           origin_insee              = coalesce(nullif(v_trip ->> 'origin_insee', ''), j.origin_insee),
           destination_insee         = coalesce(nullif(v_trip ->> 'destination_insee', ''), j.destination_insee),
           origin_finess             = coalesce(nullif(v_trip ->> 'origin_finess', ''), j.origin_finess),
           destination_finess        = coalesce(nullif(v_trip ->> 'destination_finess', ''), j.destination_finess),
           passenger_count           = coalesce((v_trip ->> 'passenger_count')::smallint, j.passenger_count),
           is_solo_long_distance     = coalesce((v_trip ->> 'is_solo_long_distance')::boolean, j.is_solo_long_distance),
           distance_km               = coalesce((v_trip ->> 'distance_km')::numeric, j.distance_km),
           empty_leg_hospitalisation = coalesce((v_trip ->> 'empty_leg_hospitalisation')::boolean, j.empty_leg_hospitalisation),
           km_rate_cents             = coalesce((v_trip ->> 'km_rate_cents')::integer, j.km_rate_cents),
           local_supplement_code     = coalesce(nullif(v_trip ->> 'local_supplement_code', ''), j.local_supplement_code),
           -- Un trajet en porte parfois DEUX — « 01 - 03 » aux cas 11, 13, 14
           -- et 16. Le tableau fait foi ; le trigger de réconciliation recale
           -- la colonne scalaire sur son plus petit élément.
           local_supplement_codes    = coalesce(
             (select array_agg(c #>> '{}')
              from jsonb_array_elements(v_trip -> 'local_supplement_codes') c),
             j.local_supplement_codes),
           -- Éligibilité au forfait Grande Ville, portée par le lieu et non
           -- déduite de la commune : voir 20260830160000.
           grande_ville_eligible     = coalesce((v_trip ->> 'grande_ville_eligible')::boolean,
                                                j.grande_ville_eligible),
           toll_badge_number         = coalesce(nullif(v_trip ->> 'toll_badge_number', ''), j.toll_badge_number),
           toll_cents                = coalesce((v_trip ->> 'toll_cents')::integer, j.toll_cents),
           is_tpmr                   = coalesce((v_trip ->> 'is_tpmr')::boolean, j.is_tpmr),
           driver_id                 = coalesce(v_driver, j.driver_id),
           vehicle_id                = coalesce(v_vehicle, j.vehicle_id)
     where j.id = v_job and j.company_id = v_company;

    if not found then
      raise exception 'transport not found'
        using errcode = 'P0002', hint = 'transport_not_found';
    end if;

    -- L'attestation appartient au TRAJET, recueillie à sa fin. La porter au
    -- niveau de la facture reviendrait à attester d'un seul geste des
    -- transports effectués des jours différents.
    if (v_trip -> 'attestation') is not null and (v_trip -> 'attestation') <> 'null'::jsonb then
      perform public.attest_transport(
        v_job,
        coalesce(v_trip -> 'attestation' ->> 'place', ''),
        coalesce(nullif(v_trip -> 'attestation' ->> 'attested_on', '')::date, current_date),
        null,
        coalesce((v_trip -> 'attestation' ->> 'signature_impossible')::boolean, false),
        coalesce((v_trip -> 'attestation' ->> 'shared_transport_refused')::boolean, false)
      );
    end if;

    v_jobs := v_jobs || v_job;
  end loop;

  -- === Prescription ========================================================
  -- Rattachée au premier trajet : c'est par lui que la readiness et le moteur
  -- tarifaire la retrouvent.
  v_node := p_payload -> 'prescription';
  if v_node is not null and v_node <> 'null'::jsonb and cardinality(v_jobs) > 0 then
    insert into public.prescriptions (
      company_id, patient_id, transport_job_id, number, issued_on, valid_until,
      prescriber_id, online_number, fund, mutual, exemption_code, coverage_rate,
      health_fund_id, mutual_id, maternity_date)
    values (v_company, v_patient, v_jobs[1],
            coalesce(nullif(v_node ->> 'number', ''), 'P-' || substr(v_jobs[1]::text, 1, 8)),
            coalesce(nullif(v_node ->> 'issued_on', '')::date, current_date),
            nullif(v_node ->> 'valid_until', '')::date,
            v_presc,
            coalesce(v_node ->> 'online_number', ''),
            coalesce(v_node ->> 'fund', ''),
            coalesce(v_node ->> 'mutual', ''),
            coalesce(v_node ->> 'exemption_code', ''),
            (v_node ->> 'coverage_rate')::smallint,
            -- La caisse et la mutuelle décident de l'acheminement du type 2 et
            -- de la part complémentaire : ce sont des RÉFÉRENCES, pas les
            -- libellés `fund` et `mutual`, qui ne servent qu'à l'affichage.
            nullif(v_node ->> 'health_fund_id', '')::uuid,
            nullif(v_node ->> 'mutual_id', '')::uuid,
            nullif(v_node ->> 'maternity_date', '')::date)
    on conflict (company_id, number) do update
      set transport_job_id = excluded.transport_job_id,
          issued_on        = excluded.issued_on,
          valid_until      = excluded.valid_until,
          prescriber_id    = excluded.prescriber_id,
          online_number    = excluded.online_number,
          fund             = excluded.fund,
          mutual           = excluded.mutual,
          exemption_code   = excluded.exemption_code,
          coverage_rate    = excluded.coverage_rate,
          health_fund_id   = coalesce(excluded.health_fund_id, public.prescriptions.health_fund_id),
          mutual_id        = coalesce(excluded.mutual_id, public.prescriptions.mutual_id),
          maternity_date   = coalesce(excluded.maternity_date, public.prescriptions.maternity_date);
  end if;

  -- === Facture =============================================================
  -- `amount_cents` et `trip_count` ne sont JAMAIS écrits : des triggers les
  -- dérivent des lignes et des trajets. Les saisir les ferait diverger du
  -- barème dès la première ligne recalculée.
  v_node := p_payload -> 'invoice';
  if v_invoice_id is null then
    v_number := public.next_invoice_number('transport');
    insert into public.invoices (
      company_id, number, kind, status, title, amount_cents,
      invoice_copy, forfait_kind, coverage_rate, advance_waiver, direct_payment,
      shared_transport_refused, subrogation, local_supplement_detail,
      attestation_city, attestation_on, issued_on)
    values (v_company, v_number, 'transport', 'brouillon',
            coalesce(nullif(v_node ->> 'title', ''), 'Transport sanitaire'), 0,
            coalesce(nullif(v_node ->> 'copy', ''), 'organisme')::public.invoice_copy_kind,
            nullif(v_node ->> 'forfait_kind', '')::public.invoice_forfait_kind,
            (v_node ->> 'coverage_rate')::smallint,
            coalesce(nullif(v_node ->> 'advance_waiver', ''), 'aucune')::public.invoice_advance_waiver,
            coalesce((v_node ->> 'direct_payment')::boolean, false),
            coalesce((v_node ->> 'shared_transport_refused')::boolean, false),
            coalesce((v_node ->> 'subrogation')::boolean, false),
            coalesce(v_node ->> 'local_supplement_detail', ''),
            coalesce(v_node ->> 'attestation_city', ''),
            nullif(v_node ->> 'attestation_on', '')::date,
            coalesce(nullif(v_node ->> 'issued_on', '')::date, current_date))
    returning id into v_invoice_id;
  else
    update public.invoices i
       set title                    = coalesce(nullif(v_node ->> 'title', ''), i.title),
           invoice_copy             = coalesce(nullif(v_node ->> 'copy', '')::public.invoice_copy_kind, i.invoice_copy),
           forfait_kind             = coalesce(nullif(v_node ->> 'forfait_kind', '')::public.invoice_forfait_kind, i.forfait_kind),
           coverage_rate            = coalesce((v_node ->> 'coverage_rate')::smallint, i.coverage_rate),
           advance_waiver           = coalesce(nullif(v_node ->> 'advance_waiver', '')::public.invoice_advance_waiver, i.advance_waiver),
           direct_payment           = coalesce((v_node ->> 'direct_payment')::boolean, i.direct_payment),
           shared_transport_refused = coalesce((v_node ->> 'shared_transport_refused')::boolean, i.shared_transport_refused),
           subrogation              = coalesce((v_node ->> 'subrogation')::boolean, i.subrogation),
           local_supplement_detail  = coalesce(v_node ->> 'local_supplement_detail', i.local_supplement_detail),
           attestation_city         = coalesce(nullif(v_node ->> 'attestation_city', ''), i.attestation_city),
           attestation_on           = coalesce(nullif(v_node ->> 'attestation_on', '')::date, i.attestation_on)
     where i.id = v_invoice_id and i.company_id = v_company;
    if not found then
      raise exception 'invoice not found'
        using errcode = 'P0002', hint = 'invoice_not_found';
    end if;
  end if;

  -- === Rattachement des trajets et tarification ============================
  if cardinality(v_jobs) > 0 then
    perform public.set_invoice_transports(v_invoice_id, v_jobs);
    perform public.apply_invoice_pricing(v_invoice_id);
  end if;

  select * into v_invoice from public.invoices i where i.id = v_invoice_id;
  return v_invoice;
end
$$;

comment on function public.upsert_b2_invoice_draft(jsonb) is
  'Matérialise un brouillon de facture 606b depuis la saisie : assuré, bénéficiaire, prescripteur, prescription, conducteur, véhicule, trajets, attestations, facture, puis rattachement et tarification. Composée des RPC existantes, jamais dupliquée.';

revoke all on function public.upsert_b2_invoice_draft(jsonb) from public, anon;
grant execute on function public.upsert_b2_invoice_draft(jsonb) to authenticated, service_role;
