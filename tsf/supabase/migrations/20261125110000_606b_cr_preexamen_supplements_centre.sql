-- =============================================================================
-- 20261125110000_606b_cr_preexamen_supplements_centre
-- CR CNDA du 25/11/2026, support papier 606b :
--  · « Détail des suppléments locaux : les suppléments ne sont pas mentionnés » ;
--  · « ce sont les montants, en euros, qui sont attendus pour la case supplément local » ;
--  · « le numéro du centre de paiement doit être renseigné ».
-- Le montant de supplément de chaque trajet et le détail (code : montant) viennent du barème, pas
-- d'une saisie. Le centre de paiement des patients de recette porte la caisse 348 et le centre 9881.
-- Rollback : supabase/rollback/20261125110000_606b_cr_preexamen_supplements_centre.sql
-- =============================================================================

create or replace function app.trip_local_supplement_cents(p_job uuid)
returns bigint
language sql
stable
set search_path = ''
as $$
  select coalesce(sum(coalesce(
           app.tariff_cents('supplement_forfaitaire_' || c, v.ads_local_organisme, v.ads_department,
             (coalesce(j.departure_at, j.scheduled_at)
                at time zone coalesce(co.timezone, 'Europe/Paris'))::date), 0)), 0)::bigint
  from public.transport_jobs j
  join public.vehicles v on v.id = j.vehicle_id
  join public.companies co on co.id = j.company_id
  cross join lateral unnest(j.local_supplement_codes) c
  where j.id = p_job;
$$;

create or replace function app.invoice_local_supplement_detail(p_jobs uuid[])
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(string_agg(x.code || ' : ' || replace(to_char(x.cents / 100.0, 'FM999990.00'), '.', ',') || ' €',
                             ' ; ' order by x.code), '')
  from (
    select distinct c as code,
           coalesce(app.tariff_cents('supplement_forfaitaire_' || c, v.ads_local_organisme, v.ads_department,
             (coalesce(j.departure_at, j.scheduled_at)
                at time zone coalesce(co.timezone, 'Europe/Paris'))::date), 0) as cents
    from public.transport_jobs j
    join public.vehicles v on v.id = j.vehicle_id
    join public.companies co on co.id = j.company_id
    cross join lateral unnest(j.local_supplement_codes) c
    where j.id = any (p_jobs)
  ) x;
$$;

update public.patients
   set payment_center = 'CPAM 348 - Centre de paiement 9881'
 where payment_center = 'CNDA TESTS';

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
  v_kind    public.invoice_forfait_kind;
  v_payload jsonb;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);

  -- Le forfait que le flux B2 écrit, par la même règle que b2_flow() : un
  -- trajet éligible au forfait Grande Ville impose FX2, quoi qu'ait coché
  -- l'utilisateur. Le document ne peut pas cocher une autre case que celle
  -- que le flux a transmise.
  v_kind := case
              when exists (select 1 from public.transport_jobs j
                           where j.id = any (v_ids) and j.grande_ville_eligible)
              then 'fx2'::public.invoice_forfait_kind
              else coalesce(v_invoice.forfait_kind, 'fx1')
            end;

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
               -- Majoration et tarif kilométrique : ceux du MOTEUR, comme
               -- dans le flux B2. Les colonnes du trajet ne sont remplies que
               -- par une saisie manuelle, et restaient « aucune » et vides
               -- pour un trajet de nuit ou de jour férié.
               pr.surcharge as surcharge_kind, j.passenger_count, j.is_solo_long_distance,
               -- Le taux d'abattement que le moteur a APPLIQUÉ au trajet — nombre de
               -- malades, ou trajet seul au-delà du seuil —, en pourcentage entier.
               -- La colonne du trajet n'est remplie que par une saisie manuelle et
               -- laissait vide la colonne « % abattement » d'un trajet partagé.
               round(coalesce(pr.abatement_pct, 0) * 100)::integer as shared_discount_percent,
               j.empty_leg_hospitalisation,
               app.trip_km_unit_cents(j.id) as km_rate_cents,
               -- TOUS les suppléments du trajet, dans la forme du cahier : « 01 - 03 ».
               -- Le tableau est la source de vérité du moteur ; la colonne scalaire
               -- n'en portait que le premier.
               coalesce(nullif(array_to_string(j.local_supplement_codes, ' - '), ''),
                        j.local_supplement_code) as local_supplement_code,
               app.trip_local_supplement_cents(j.id) as local_supplement_cents,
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
        cross join lateral app.trip_pricing(j.id, v_kind) pr
        left join public.invoice_transports t
               on t.transport_job_id = j.id and t.invoice_id = p_invoice_id
        where j.id = any (v_ids)
      ) x
    ), '[]'::jsonb),
    'lines', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.code)
      from (
        -- LA GRILLE DU 606b NE COMPTE QUE TROIS COLONNES.
        --
        -- « Dépense réelle », « part organisme », « part assuré » : le
        -- formulaire papier n'a pas de colonne pour l'organisme complémentaire.
        -- Sa part assuré est donc la part NON COUVERTE PAR L'AMO, quel qu'en
        -- soit le payeur — c'est la case « dispense d'avance des frais » qui
        -- dit qui l'avance, pas la grille.
        --
        -- L'instantané additionne donc les deux pour ce que le document
        -- imprime, et conserve `amc_cents` à part pour la traçabilité. Le flux
        -- B2, lui, les distingue : type 5 « total AMC » et « participation
        -- assuré » sont deux zones différentes.
        select l.code, l.base_cents, l.organisme_cents,
               l.insured_cents + l.amc_cents as insured_cents,
               l.amc_cents
        from public.invoice_lines l where l.invoice_id = p_invoice_id
      ) x
    ), '[]'::jsonb),
    'totals', (
      select jsonb_build_object(
        'base_cents',      coalesce(sum(l.base_cents), 0),
        'organisme_cents', coalesce(sum(l.organisme_cents), 0),
        'insured_cents',   coalesce(sum(l.insured_cents + l.amc_cents), 0),
        'amc_cents',       coalesce(sum(l.amc_cents), 0)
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
      'forfait_kind', v_kind,
      'coverage_rate', v_invoice.coverage_rate,
      'advance_waiver', v_invoice.advance_waiver,
      'direct_payment', v_invoice.direct_payment,
      'shared_transport_refused', v_invoice.shared_transport_refused,
      'subrogation', v_invoice.subrogation,
      'local_supplement_detail',
        coalesce(nullif(v_invoice.local_supplement_detail, ''), app.invoice_local_supplement_detail(v_ids))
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
