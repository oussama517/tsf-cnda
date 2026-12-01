-- =============================================================================
-- 20261125100000_correctifs_cr_preexamen_cnda
-- Pré-examen CNDA du 25/11/2026 : corrections des causes établies.
-- Rollback : supabase/rollback/20261125100000_correctifs_cr_preexamen_cnda.sql
--
--  1. Type 1, positions 11-16 : origine du fichier laissée à blanc (tous les cas).
--  2. Forfait Grande Ville déduit de la commune : les 12 villes de la convention-cadre
--     du 29/07/2025 (Paris, Marseille, Lyon, Toulouse, Nice, Nantes, Strasbourg, Montpellier,
--     Bordeaux, Lille, Rennes, Grenoble) et les départements 92, 93, 94. Les cas du cahier
--     partant de Grenoble ou de Lyon passent en FX2 (CR : « code acte erroné » en T4A).
--  3. Aller/retour à vide : le coefficient 25 % / 50 % MAJORE le tarif km (CDC § 4.2).
--  4. TMR : prix unitaire = tarif TPMR, quantité = nombre de trajets TPMR (CDC § 6.5).
--  5. Nuit prioritaire sur Dimanche/JF (CDC § 4.3, Annexe 30 cas 17).
--  6. Contrôle FORFAIT-001 : FX1 et FX2 ne coexistent pas dans une facture (cas NP 01).
--  7. Cas 17 à 20 (HTP) : taux 55 (Annexe 30, « TP contre TP »).
-- La liste des villes reste à confirmer par le CNDA ; les établissements FINESS éligibles
-- restent portés par la donnée explicite du trajet (cas 23).
-- =============================================================================

create or replace function app.is_grande_ville_insee(p_insee text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_insee is not null and (
       p_insee in ('13055', '06088', '31555', '69123', '67482', '34172', '35238', '33063',
                   '59350', '38185', '44109', '75056')
    or p_insee ~ '^(75[0-9]{3}|132[0-9]{2}|6938[1-9]|92[0-9]{3}|93[0-9]{3}|94[0-9]{3})$'
  );
$$;

comment on function app.is_grande_ville_insee(text) is
  'Commune ouvrant droit au forfait Grande Ville : 12 villes de la convention-cadre du 29/07/2025 (avec arrondissements de Paris, Marseille, Lyon) et départements 92, 93, 94. Liste à confirmer par le CNDA.';

create or replace function app.set_grande_ville_eligible()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.grande_ville_eligible := coalesce(new.grande_ville_eligible, false)
    or app.is_grande_ville_insee(new.origin_insee)
    or app.is_grande_ville_insee(new.destination_insee);
  return new;
end
$$;

drop trigger if exists transport_jobs_grande_ville on public.transport_jobs;
create trigger transport_jobs_grande_ville
  before insert or update of origin_insee, destination_insee, grande_ville_eligible
  on public.transport_jobs
  for each row execute function app.set_grande_ville_eligible();

update public.cnda_case_library
   set scenario = jsonb_set(scenario, '{coverage_rate}', '55'::jsonb)
 where case_code in ('17', '18', '19', '20');

create or replace function app.trip_time_context(
  p_departure timestamptz,
  p_arrival   timestamptz,
  p_timezone  text,
  p_department text default null
)
returns public.transport_surcharge
language plpgsql
stable
set search_path = ''
as $$
declare
  v_start timestamp := p_departure at time zone coalesce(p_timezone, 'Europe/Paris');
  v_end   timestamp := coalesce(p_arrival at time zone coalesce(p_timezone, 'Europe/Paris'),
                                p_departure at time zone coalesce(p_timezone, 'Europe/Paris'));
  v_night_from numeric := coalesce(app.tariff_numeric('nuit_heure_debut'), 20);
  v_night_to   numeric := coalesce(app.tariff_numeric('nuit_heure_fin'), 8);
  v_sat_from   numeric := coalesce(app.tariff_numeric('majoration_samedi_heure_debut'), 12);
  v_cursor timestamp;
  v_minutes_total integer := 0;
  v_minutes_night integer := 0;
  v_hour numeric;
  v_dow  integer;
begin
  if v_end < v_start then
    v_end := v_start;
  end if;

  -- 0. Jour férié : il l'emporte, comme avant (la plage de nuit d'un férié reste « férié »).
  if app.is_french_holiday(v_start::date, p_department) then
    return 'ferie';
  end if;

  -- 1. Samedi / dimanche : la majoration Dimanche/JF vise un trajet DE JOUR (CDC taxis § 4.3,
  -- Annexe 30 cas 17). Un samedi après 20 h ou un dimanche avant 8 h est donc « Nuit » si plus
  -- de la moitié du temps de trajet tombe dans la plage de nuit.
  v_cursor := v_start;
  while v_cursor < v_end loop
    v_minutes_total := v_minutes_total + 1;
    v_hour := extract(hour from v_cursor);
    if v_hour >= v_night_from or v_hour < v_night_to then
      v_minutes_night := v_minutes_night + 1;
    end if;
    v_cursor := v_cursor + interval '1 minute';
  end loop;

  v_dow  := extract(dow from v_start);
  v_hour := extract(hour from v_start);

  -- La nuit prime sur la majoration week-end aux deux bornes documentées : un samedi (prise en
  -- charge après 12 h) et un dimanche avant 8 h. Un dimanche soir reste Dimanche/JF.
  if (v_dow = 6 and v_hour >= v_sat_from) or (v_dow = 0 and v_hour < v_night_to) then
    if (v_minutes_total = 0 and (v_hour >= v_night_from or v_hour < v_night_to))
       or v_minutes_night * 2 > v_minutes_total then
      return 'nuit';
    end if;
    return 'ferie';
  end if;

  if v_dow = 0 then
    return 'ferie';
  end if;

  if v_minutes_total = 0 then
    if v_hour >= v_night_from or v_hour < v_night_to then
      return 'nuit';
    end if;
  elsif v_minutes_night * 2 > v_minutes_total then
    return 'nuit';
  end if;

  return 'aucune';
end
$$;

create or replace function app.trip_pricing(
  p_transport_job_id uuid,
  p_forfait_kind     public.invoice_forfait_kind
)
returns table (
  transport_job_id  uuid,
  surcharge         public.transport_surcharge,
  forfait_cents     bigint,
  km_cents          bigint,
  supplement_cents  bigint,
  toll_cents        bigint,
  tpmr_cents        bigint,
  abatement_pct     numeric,
  solo_threshold_km numeric,
  billable_km       numeric,
  abatement_cents   bigint
)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_job       public.transport_jobs;
  v_vehicle   public.vehicles;
  v_timezone  text;
  v_on        date;
  v_org       text;
  v_dep       text;
  v_surcharge public.transport_surcharge;
  v_majoration numeric := 0;
  v_abatement  numeric := 0;
  v_forfait   numeric := 0;
  v_km        numeric := 0;
  v_supp      numeric := 0;
  v_tpmr      numeric := 0;
  v_min_km    numeric;
  v_km_rate   numeric;
  v_billable  numeric;
  v_empty_coef numeric;
  v_threshold numeric;
  v_brut_f    numeric;
  v_brut_k    numeric;
  v_brut_s    numeric;
begin
  select * into v_job from public.transport_jobs j where j.id = p_transport_job_id;
  if not found then
    raise exception 'transport not found'
      using errcode = 'P0002', hint = 'transport_not_found';
  end if;

  select c.timezone into v_timezone from public.companies c where c.id = v_job.company_id;
  select * into v_vehicle from public.vehicles v where v.id = v_job.vehicle_id;

  v_org := v_vehicle.ads_local_organisme;
  v_dep := v_vehicle.ads_department;
  v_on  := (coalesce(v_job.departure_at, v_job.scheduled_at)
            at time zone coalesce(v_timezone, 'Europe/Paris'))::date;

  v_surcharge := app.trip_time_context(
    coalesce(v_job.departure_at, v_job.scheduled_at), v_job.arrival_at,
    coalesce(v_timezone, 'Europe/Paris'), v_dep
  );

  if v_surcharge = 'nuit' then
    v_majoration := coalesce(app.tariff_numeric('majoration_nuit', v_org, v_dep, v_on), 0);
  elsif v_surcharge = 'ferie' then
    v_majoration := coalesce(app.tariff_numeric('majoration_ferie', v_org, v_dep, v_on), 0);
  end if;

  -- Abattement de transport partagé. Le trajet seul au-delà du seuil a son
  -- propre taux et remplace celui du nombre de patients : c'est ce que traduit
  -- l'acte traceur AB0, qui exclut AB2/AB3/AB4.
  v_threshold := coalesce(app.tariff_numeric('seuil_trajet_seul_km', v_org, v_dep, v_on), 30);
  if v_job.is_solo_long_distance then
    v_abatement := coalesce(app.tariff_numeric('abattement_trajet_seul', v_org, v_dep, v_on), 0);
  elsif v_job.passenger_count >= 4 then
    v_abatement := coalesce(app.tariff_numeric('abattement_4_patients', v_org, v_dep, v_on), 0);
  elsif v_job.passenger_count = 3 then
    v_abatement := coalesce(app.tariff_numeric('abattement_3_patients', v_org, v_dep, v_on), 0);
  elsif v_job.passenger_count = 2 then
    v_abatement := coalesce(app.tariff_numeric('abattement_2_patients', v_org, v_dep, v_on), 0);
  end if;

  -- --- Forfait : un par trajet ---------------------------------------------
  v_forfait := coalesce(
    app.tariff_cents(case when p_forfait_kind = 'fx2' then 'forfait_fx2' else 'forfait_fx1' end,
                     v_org, v_dep, v_on), 0);

  -- --- Composante kilométrique ---------------------------------------------
  -- Le forfait couvre une distance minimale ; seuls les kilomètres au-delà se
  -- facturent.
  v_min_km  := coalesce(app.tariff_numeric('forfait_distance_min_km', v_org, v_dep, v_on), 0);
  v_km_rate := coalesce(app.tariff_cents('tarif_km', v_org, v_dep, v_on), 0);
  v_billable := greatest(coalesce(v_job.distance_km, 0) - v_min_km, 0);
  v_km := round(v_billable * v_km_rate, 0);

  -- Aller ou retour à vide lié à une hospitalisation : coefficient réduit,
  -- différent avant et après le seuil kilométrique.
  if v_job.empty_leg_hospitalisation then
    if coalesce(v_job.distance_km, 0) >= coalesce(app.tariff_numeric('vide_seuil_km', v_org, v_dep, v_on), 50) then
      v_empty_coef := coalesce(app.tariff_numeric('vide_coefficient_apres_seuil', v_org, v_dep, v_on), 1);
    else
      v_empty_coef := coalesce(app.tariff_numeric('vide_coefficient_avant_seuil', v_org, v_dep, v_on), 1);
    end if;
    -- CDC § 4.2 : tarif km appliqué = tarif de base x (100 % + coefficient à vide) — 25 % avant
    -- le seuil n°1, 50 % à partir du seuil. Le coefficient MAJORE le tarif, il ne le réduit pas.
    v_km := round(v_billable * round(v_km_rate * (1 + v_empty_coef), 0), 0);
  end if;

  -- --- Suppléments forfaitaires locaux --------------------------------------
  -- Résolus par CODE depuis le barème de la caisse : un montant saisi à la main
  -- pourrait ne figurer dans aucun barème.
  --
  -- Un trajet en porte parfois DEUX — les cas 11, 13, 14 et 16 du cahier de
  -- test alignent « 01 - 03 ». La version précédente ne lisait que la colonne
  -- scalaire et perdait le second, non pas seulement à l'écriture du flux mais
  -- dès le calcul du montant. On somme désormais le tableau, qui est la source
  -- de vérité ; un code absent du barème vaut zéro et non une erreur, pour que
  -- l'écart se voie sur la facture plutôt que d'interrompre la tarification.
  select coalesce(sum(coalesce(
           app.tariff_cents('supplement_forfaitaire_' || c, v_org, v_dep, v_on), 0)), 0)
    into v_supp
  from unnest(v_job.local_supplement_codes) c;

  -- --- TPMR ----------------------------------------------------------------
  if v_job.is_tpmr then
    v_tpmr := coalesce(app.tariff_cents('tarif_tpmr', v_org, v_dep, v_on), 0);
  end if;

  -- Majoration puis abattement, arrondis au centime à chaque étape.
  -- Le montant majoré est retenu avant abattement : c'est sa différence avec
  -- le net qui donne le « montant des abattements » attendu par le type 4T,
  -- que reconstituer depuis le net ferait diverger d'un centime.
  -- LA MAJORATION NE PORTE QUE SUR LE TARIF SOCLE.
  --
  -- « Une majoration de 50 % du montant est appliquée sur l'ensemble des
  --   composantes du TARIF SOCLE (forfait prise en charge et accompagnement,
  --   forfait Grande Ville et tarif kilométrique) […] »
  --
  -- L'énumération est limitative, et le supplément forfaitaire départemental
  -- n'y figure pas : il est institué ailleurs dans l'annexe, au même titre que
  -- le péage, le TPMR et le supplément DROM. Le majorer surfacturait huit cas
  -- du cahier — 08, 09, 13, 14, 15, 16, 18 et 19 — de la moitié du supplément.
  --
  -- L'ABATTEMENT, LUI, LE COUVRE BIEN.
  --
  -- « […] sur la totalité des composantes de la tarification, majoration nuit,
  --   dimanche et jour férié incluse, MAIS HORS FRAIS DE PÉAGE ET SUPPLÉMENT
  --   TPMR. » Le supplément local n'étant pas exclu, il est abattu — c'est ce
  --   que fait la ligne correspondante plus bas, inchangée.
  v_brut_f := round(v_forfait * (1 + v_majoration), 0);
  v_brut_k := round(v_km      * (1 + v_majoration), 0);
  v_brut_s := round(v_supp, 0);

  v_forfait := round(v_brut_f * (1 - v_abatement), 0);
  v_km      := round(v_brut_k * (1 - v_abatement), 0);
  v_supp    := round(v_brut_s * (1 - v_abatement), 0);

  return query select
    v_job.id, v_surcharge,
    v_forfait::bigint, v_km::bigint, v_supp::bigint,
    coalesce(v_job.toll_cents, 0)::bigint, v_tpmr::bigint,
    v_abatement, v_threshold,
    v_billable,
    ((v_brut_f + v_brut_k + v_brut_s)
      - (v_forfait + v_km + v_supp))::bigint;
end
$$;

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
  v_chain        record;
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

  -- FORFAIT-001 (CDC taxis § 4.1) : une facture ne porte qu'un seul type de forfait. FX1 et FX2
  -- ne peuvent pas coexister : tous les trajets ouvrent droit au forfait Grande Ville, ou aucun.
  if exists (select 1 from public.transport_jobs j where j.id = any (v_ids) and j.grande_ville_eligible)
     and exists (select 1 from public.transport_jobs j where j.id = any (v_ids) and not j.grande_ville_eligible) then
    return query select 'invoice.mixed_forfait', 'invoice', v_invoice.id,
      'invoice.forfait_kind',
      'Forfaits FX1 et FX2 incompatibles : les trajets n''ouvrent pas tous droit au forfait Grande Ville, scindez la facture',
      'error';
  end if;

  -- CAS NON PASSANT NP 01 — deux trajets d'une même journée doivent s'enchaîner.
  --
  -- Le patient déposé quelque part y est repris : le départ d'un trajet est
  -- l'arrivée du précédent, quand les deux tombent le même jour.
  --
  -- CETTE LECTURE VIENT DES CAS PASSANTS, ET NON D'UNE SUPPOSITION. Tous les
  -- cas multi-trajets du cahier s'enchaînent dans la journée — le cas 15 fait
  -- Bourgoin puis Valence puis retour à Bourgoin le 01/07, le cas 16 alterne
  -- Grenoble et Lyon les 14 et 15/07. Le cas NP 01, lui, dépose le patient à
  -- Valence à 11 h 16 et le reprend à Grenoble à 17 h le même jour, sans que
  -- rien n'explique le trajet intermédiaire.
  --
  -- La contrainte ne vaut QUE dans la journée : les cas 19 et 22 répètent le
  -- même trajet à une ou deux semaines d'intervalle, et sont passants.
  --
  -- Le motif exact reste à confronter au § 2.4.1 du cahier des charges
  -- éditeurs ; le message énonce donc le FAIT CONSTATÉ, et non une clause.
  for v_chain in
    select j.id,
           j.origin_insee,
           coalesce(j.departure_at, j.scheduled_at) as started_at,
           lag(j.destination_insee) over w as previous_arrival
    from public.transport_jobs j
    where j.id = any (v_ids)
    window w as (
      partition by (coalesce(j.departure_at, j.scheduled_at)
                    at time zone coalesce(v_company.timezone, 'Europe/Paris'))::date
      order by coalesce(j.departure_at, j.scheduled_at)
    )
  loop
    if v_chain.previous_arrival is not null
       and v_chain.origin_insee is not null
       and v_chain.origin_insee <> v_chain.previous_arrival then
      return query select 'transport.chain_broken', 'transport', v_chain.id,
        'transport.origin_insee',
        format(
          'Trajets du %s incohérents : celui de %s part de la commune %s alors que le précédent a déposé le patient à %s.',
          to_char(v_chain.started_at at time zone coalesce(v_company.timezone, 'Europe/Paris'), 'DD/MM/YYYY'),
          to_char(v_chain.started_at at time zone coalesce(v_company.timezone, 'Europe/Paris'), 'HH24"h"MI'),
          v_chain.origin_insee, v_chain.previous_arrival
        ), 'error';
    end if;
  end loop;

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

CREATE OR REPLACE FUNCTION public.b2_flow(p_batch_id uuid)
 RETURNS TABLE(line_number integer, record_type text, content text)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_batch    public.transmission_batches;
  v_company  public.companies;
  v_invoice  public.invoices;
  v_patient  public.patients;
  v_insured  public.insureds;
  v_pres     public.prescriptions;
  v_presc    public.prescribers;
  v_line     public.invoice_lines;
  v_tracer   record;
  v_job      record;
  v_price    record;
  v_rec      text;
  v_ps       text;
  v_nir      text;
  v_fact     text;
  v_lot      text;
  v_tz       text;
  v_n        integer := 0;
  v_ids      uuid[];
  v_seq      integer;
  v_trips    integer;
  v_rate     integer;
  v_first    date;
  v_total    bigint;
  v_amo      bigint;
  v_assure   bigint;
  v_amc      bigint;
  -- Compteurs de lot, alimentés au fil de l'eau pour les types 5 et 6.
  -- v_nb_actes : TOUS les enregistrements de type 4 (4A, 4T, 4U et 4), pour le
  --   « nombre d'enregistrements de type 4 » du type 5 — norme B2 juin 2007,
  --   type 5 pos 39-41 : « quel que soit le complément de type ».
  -- v_nb_lignes_actes : uniquement les LIGNES ACTES (type 4 et 4A), sans le
  --   complément 4T ni le détail transport 4U, pour le « nombre de lignes
  --   actes » du type 6 — norme B2 juin 2007, type 6 pos 14-17 : « type 3, 4,
  --   4A ».
  -- v_nb_t2 : la famille type 2 entière (2, 2A, 2B, 2C, 2E, 2M, 2P, 2S), pour la
  --   « comptabilisation des enregistrements de type 2 » du type 6 — norme B2
  --   juin 2007, type 6 pos 18-21. Le « nombre de factures » (pos 11-13) compte
  --   lui les seuls 2/2A et s'appuie sur v_nb_fact.
  v_nb_fact  integer := 0;
  v_nb_actes integer := 0;
  v_nb_lignes_actes integer := 0;
  v_nb_t2    integer := 0;
  v_nb_t5    integer := 0;
  v_sum_fact bigint := 0;
  v_sum_amo  bigint := 0;
  v_sum_amc  bigint := 0;
  -- Ventilation kilométrique du type 4T.
  v_km_n_inf numeric := 0;
  v_km_n_sup numeric := 0;
  v_km_u_inf numeric := 0;
  v_km_u_sup numeric := 0;
  v_km_f_inf numeric := 0;
  v_km_f_sup numeric := 0;
  v_qt_nuit  integer := 0;
  v_qt_ferie integer := 0;
  v_nb_peage integer := 0;
  v_mt_peage bigint := 0;
  v_mt_abat  bigint := 0;
  v_pu_km    bigint := 0;
  v_route    record;
  v_kind     public.invoice_forfait_kind;
begin
  select * into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  select * into v_company from public.companies c where c.id = v_batch.company_id;
  v_tz  := coalesce(v_company.timezone, 'Europe/Paris');
  v_ps  := coalesce(v_company.am_number, '');
  -- Seul le rang du lot est numérique : « LOT-2026-046 » livrerait
  -- « 2026046 », dont la troncature à trois chiffres garderait « 202 ».
  v_lot := coalesce(substring(v_batch.number from '[0-9]+$'), '0');

  -- === Type 000 : en-tête de fichier =======================================
  v_rec := app.b2_record('000');
  v_rec := app.b2_set(v_rec, '000', 'type_emetteur',       coalesce(v_company.b2_emitter_type, ''));
  v_rec := app.b2_set(v_rec, '000', 'numero_emetteur',
                      coalesce(nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''), v_ps));
  v_rec := app.b2_set(v_rec, '000', 'type_destinataire',   coalesce(v_company.b2_recipient_type, ''));
  -- ETS-DT-003 [00028] : ce numéro se COMPOSE, il ne se saisit pas. La règle
  -- vit dans app.b2_company_recipient_number(), pas ici.
  v_rec := app.b2_set(v_rec, '000', 'numero_destinataire',
                      app.b2_company_recipient_number(v_company));
  -- Identification du fichier : le rang du lot suffit à le distinguer pendant
  -- les 160 jours de rétention du serveur Frontal.
  v_rec := app.b2_set(v_rec, '000', 'identification_fichier', v_lot);
  v_rec := app.b2_set(v_rec, '000', 'date_creation',
                      to_char(coalesce(v_batch.prepared_at, now()) at time zone v_tz, 'YYMMDD'));
  -- Le volet technique impose d'y porter le nom du logiciel : c'est par cette
  -- zone que le CNDA identifie les flux pendant les tests à distance.
  -- VALID-PTV-001 § 6.4 y veut aussi le nom de l'éditeur : c'est par cette
  -- zone que le service Validation reconnaît nos flux parmi ceux de tous les
  -- éditeurs en campagne. La composition vit dans app.b2_zone_message().
  v_rec := app.b2_set(v_rec, '000', 'zone_message', app.b2_zone_message(v_company));
  v_n := v_n + 1;
  return query select v_n, '000'::text, v_rec;

  -- === Type 1 : en-tête de lot =============================================
  v_rec := app.b2_record('1');
  v_rec := app.b2_set(v_rec, '1', 'numero_ps', v_ps);
  -- T1 positions 11-16 : l'origine du fichier est laissée à blanc (CR CNDA du 25/11/2026).
  v_rec := app.b2_set(v_rec, '1', 'origine_fichier', '');
  v_rec := app.b2_set(v_rec, '1', 'organisme_destinataire',
                      coalesce(v_company.b2_settings ->> 'caisse', ''));
  v_rec := app.b2_set(v_rec, '1', 'numero_lot', v_lot);
  v_rec := app.b2_set(v_rec, '1', 'raison_sociale', upper(coalesce(v_company.name, '')));
  v_rec := app.b2_set(v_rec, '1', 'date_creation_lot',
                      to_char(coalesce(v_batch.prepared_at, now()) at time zone v_tz, 'YYMMDD'));
  v_n := v_n + 1;
  return query select v_n, '1'::text, v_rec;

  -- === Une facture après l'autre ===========================================
  for v_invoice in
    select i.* from public.invoices i
    join public.transmission_batch_invoices l on l.invoice_id = i.id
    where l.batch_id = p_batch_id
    order by i.number
  loop
    v_ids   := app.invoice_transport_ids(v_invoice.id);
    v_trips := cardinality(v_ids);
    v_fact  := v_invoice.number;

    -- Le forfait Grande Ville n'est pas un choix de saisie.
    --
    -- Le § 9.2 du cahier des charges range les montants calculés parmi les
    -- données NON FORÇABLES. Dès qu'un trajet de la facture ouvre droit au
    -- forfait Grande Ville, c'est FX2 qui s'applique, quoi qu'ait coché
    -- l'utilisateur — sans quoi le cas 23 dépendrait d'une case à cocher.
    v_kind := case
                when exists (select 1 from public.transport_jobs j
                             where j.id = any (v_ids) and j.grande_ville_eligible)
                then 'fx2'::public.invoice_forfait_kind
                else coalesce(v_invoice.forfait_kind, 'fx1')
              end;

    select p.* into v_patient
    from public.patients p
    join public.transport_jobs j on j.patient_id = p.id
    where j.id = v_ids[1];

    v_insured := null;
    if v_patient.insured_id is not null then
      select * into v_insured from public.insureds s where s.id = v_patient.insured_id;
    end if;

    v_pres  := null;
    v_presc := null;
    select * into v_pres
    from public.prescriptions pr
    where pr.transport_job_id = any (v_ids)
    order by pr.issued_on desc limit 1;

    if v_pres.prescriber_id is not null then
      select * into v_presc from public.prescribers pb where pb.id = v_pres.prescriber_id;
    end if;

    -- Le NIR porté par la facture est celui de l'ASSURÉ dès qu'il diffère de
    -- celui du bénéficiaire : c'est lui qui ouvre les droits.
    v_nir  := coalesce(v_insured.nir, v_patient.nir, '');
    v_rate := coalesce(v_pres.coverage_rate, v_invoice.coverage_rate, 100);

    select min(coalesce(j.departure_at, j.scheduled_at) at time zone v_tz)::date
      into v_first
    from public.transport_jobs j where j.id = any (v_ids);

    -- --- Type 2 : la facture ----------------------------------------------
    v_rec := app.b2_record('2');
    v_rec := app.b2_stamp(v_rec, '2', v_ps, v_nir, v_fact);
    -- Complément du type (36) : « obligatoire dans toutes les autres normes
    -- (sauf CP) […] à compléter avec la lettre A » (norme B2, type 2), et le
    -- type 2 est ici suivi d'un 2E. Annexe 30 : « A ».
    v_rec := overlay(v_rec placing 'A' from 36 for 1);
    v_rec := app.b2_set(v_rec, '2', 'date_facturation', to_char(v_invoice.issued_on, 'YYMMDD'));
    -- Régime, caisse et centre sont ceux de l'ASSURÉ, pas de l'entreprise : la
    -- norme impose de scinder les lots par organisme débiteur, ce que des
    -- valeurs de société rendrait impossible.
    -- Régime, caisse et centre viennent du RÉFÉRENTIEL de caisses quand la
    -- prescription en désigne une, et des codes portés par le bénéficiaire
    -- sinon. `app.invoice_routing` résout cet ordre à une seule place : le
    -- dupliquer ici ferait diverger l'acheminement du fichier de celui du lot.
    select * into v_route from app.invoice_routing(v_invoice.id);
    v_rec := app.b2_set(v_rec, '2', 'code_grand_regime',   coalesce(v_route.grand_regime, ''));
    v_rec := app.b2_set(v_rec, '2', 'caisse_gestionnaire', coalesce(v_route.caisse, ''));
    v_rec := app.b2_set(v_rec, '2', 'centre_gestionnaire', coalesce(v_route.centre, ''));
    -- Zones de l'organisme complémentaire, jusqu'ici laissées à blanc faute
    -- d'une mutuelle structurée.
    v_rec := app.b2_set(v_rec, '2', 'type_contrat_oc', coalesce(v_route.contract_type, ''));
    v_rec := app.b2_set(v_rec, '2', 'numero_oc',       coalesce(v_route.oc_number, ''));
    v_rec := app.b2_set(v_rec, '2', 'nature_piece_justificative',
                        coalesce(v_patient.rights_proof_kind, '0'));
    v_rec := app.b2_set(v_rec, '2', 'numero_prescripteur', coalesce(v_presc.am_number, ''));
    -- Positions 113-114. Le plan la portait depuis l'origine, rien ne
    -- l'alimentait : deux caractères numériques obligatoires partaient à zéro.
    -- Le mémento impose la spécialité « 01 » pour le prescripteur du cahier.
    v_rec := app.b2_set(v_rec, '2', 'specialite_prescripteur',
                        coalesce(v_presc.specialty, ''));
    if v_pres.issued_on is not null then
      v_rec := app.b2_set(v_rec, '2', 'date_prescription', to_char(v_pres.issued_on, 'YYMMDD'));
    end if;
    v_rec := app.b2_set(v_rec, '2', 'nature_assurance', coalesce(v_patient.insurance_nature, ''));
    -- Zone OBLIGATOIRE (norme B2 juin 2007, type 2, position 79). « 0 » dit
    -- « pas d'exonération » : à blanc, elle ne disait rien. Pour la maternité
    -- (30), l'accident du travail (41) et la prévention (90), l'annexe 9 la
    -- veut « toujours à zéro » : la prise en charge vient de la nature.
    v_rec := app.b2_set(v_rec, '2', 'justification_exoneration',
                        case
                          when coalesce(v_patient.insurance_nature, '') in ('30', '41', '90') then '0'
                          else coalesce(nullif(btrim(coalesce(v_pres.exemption_code, '')), ''), '0')
                        end);
    -- Positions 80 à 85, AAMMJJ : « obligatoire avec une nature d'assurance
    -- 30 maternité ». La date présumée de grossesse vit sur la prescription.
    if coalesce(v_patient.insurance_nature, '') = '30' and v_pres.maternity_date is not null then
      v_rec := app.b2_set(v_rec, '2', 'date_maternite', to_char(v_pres.maternity_date, 'YYMMDD'));
    end if;
    if v_patient.birth_date is not null then
      v_rec := app.b2_set(v_rec, '2', 'date_naissance', to_char(v_patient.birth_date, 'YYMMDD'));
    end if;
    v_rec := app.b2_set(v_rec, '2', 'rang_naissance', coalesce(v_patient.birth_rank, 1)::text);
    -- Destinataire du règlement : 15 en dispense totale, 05 en partielle, 00
    -- en paiement direct. Le formulaire lie ce code à la case cochée.
    v_rec := app.b2_set(v_rec, '2', 'destinataire_reglement',
                        case v_invoice.advance_waiver
                          when 'totale'    then '15'
                          when 'partielle' then '05'
                          else '00' end);
    v_n := v_n + 1; v_nb_t2 := v_nb_t2 + 1;
    return query select v_n, '2'::text, v_rec;

    -- --- Type 2E : identification du prescripteur --------------------------
    -- Émis seulement s'il porte une donnée : un 2E vide occuperait une ligne
    -- du lot sans rien identifier.
    if coalesce(v_presc.rpps, '') <> '' or coalesce(v_presc.structure_identifier, '') <> '' then
      v_rec := app.b2_record('2E');
      v_rec := app.b2_stamp(v_rec, '2E', v_ps, v_nir, v_fact);
      v_rec := app.b2_set(v_rec, '2E', 'rpps_prescripteur', coalesce(v_presc.rpps, ''));
      v_rec := app.b2_set(v_rec, '2E', 'structure_prescripteur',
                          coalesce(v_presc.structure_identifier, ''));
      -- Le 2E appartient à la famille type 2 : il est compté dans la
      -- comptabilisation des enregistrements de type 2 du type 6 (norme B2 juin
      -- 2007, type 6 pos 18-21 : 2, 2A, 2B, 2C, 2E, 2M, 2P, 2S).
      v_n := v_n + 1; v_nb_t2 := v_nb_t2 + 1;
      return query select v_n, '2E'::text, v_rec;
    end if;

    -- --- Type 4A : le forfait, un seul par facture -------------------------
    select * into v_line from public.invoice_lines l
    where l.invoice_id = v_invoice.id and l.code = 'fx';

    v_rec := app.b2_record('4A');
    v_rec := app.b2_stamp(v_rec, '4A', v_ps, v_nir, v_fact);
    v_rec := app.b2_set(v_rec, '4A', 'numero_executant', v_ps);
    -- Zones numériques non servies (pas de salarié) : zéros, norme § 27.
    v_rec := app.b2_set(v_rec, '4A', 'zone_tarif_executant', '0');
    v_rec := app.b2_set(v_rec, '4A', 'specialite_executant', '0');
    -- Séquence : « toujours à zéro » (norme, type 4, 37-38).
    v_rec := app.b2_set(v_rec, '4A', 'sequence', '0');
    -- Code lieu (121) : « Transports : valeur 1 » (norme B2, type 4).
    v_rec := app.b2_set(v_rec, '4A', 'code_lieu', '1');
    v_rec := app.b2_set(v_rec, '4A', 'date_acte', to_char(v_first, 'YYMMDD'));
    v_rec := app.b2_set(v_rec, '4A', 'code_acte', upper(v_kind::text));
    v_rec := app.b2_set(v_rec, '4A', 'quantite', '1');
    v_rec := app.b2_set(v_rec, '4A', 'coefficient', '100');
    -- Le dénombrement du 4A est le nombre d'enregistrements 4U qui suivent :
    -- c'est par lui que le destinataire vérifie qu'aucun trajet ne manque.
    v_rec := app.b2_set(v_rec, '4A', 'denombrement', v_trips::text);
    v_rec := app.b2_set(v_rec, '4A', 'prix_unitaire', coalesce(v_line.base_cents, 0)::text);
    -- C2S, TP AMO & AMC (Annexe 30, CONVENTION CAS 15) : même ligne qu'en AMO seul
    -- (base = dépense, taux 055, AMO = 55 %), la part AMC (122-128) étant le reste.
    v_rec := app.b2_set(v_rec, '4A', 'base_remboursement', coalesce(v_line.base_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'taux_remboursement', v_rate::text);
    v_rec := app.b2_set(v_rec, '4A', 'montant_amc', coalesce(v_line.amc_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'montant_amo', coalesce(v_line.organisme_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'depense', coalesce(v_line.base_cents, 0)::text);
    -- Code accord préalable (type 4 pos 50) : 9 = acte NON soumis à accord
    -- préalable. Les transports taxi des cas CNDA ne sont pas soumis à entente
    -- préalable ; avec 9, la « date de demande d'accord préalable » (pos 44-49)
    -- est FACULTATIVE et reste vide (norme B2 juin 2007, type 4, p. 76-77).
    -- Sans ce 9 le code valait 0 (zérotage par défaut) → le central exigeait la
    -- date → rejet NOEMIE 0021 « ABSENCE DATE ENVOI ENTENTE PREAL. ».
    v_rec := app.b2_set(v_rec, '4A', 'code_accord_prealable', '9');
    -- 4A = ligne acte (forfait) : comptée dans le type 5 (tous type 4) ET dans
    -- le type 6 (lignes actes = type 3, 4, 4A).
    v_n := v_n + 1; v_nb_actes := v_nb_actes + 1; v_nb_lignes_actes := v_nb_lignes_actes + 1;
    return query select v_n, '4A'::text, v_rec;

    -- --- Type 4T : la valorisation du transport ----------------------------
    -- Toutes ses zones numériques valent déjà zéro : celles que l'Annexe 29
    -- ordonne de forcer à « 0 » pour le taxi le sont donc sans être nommées.
    -- Seules les zones que la convention taxi alimente sont écrites.
    --
    -- La ventilation kilométrique inf/sup est prise au seuil de trajet seul
    -- résolu par le moteur tarifaire — 30 km au national, 33 pour l'Isère.
    -- C'est une LECTURE de l'annexe, consignée dans CNDA_CONFORMITY.md.
    v_km_n_inf := 0; v_km_n_sup := 0;
    v_km_u_inf := 0; v_km_u_sup := 0;
    v_km_f_inf := 0; v_km_f_sup := 0;
    v_qt_nuit  := 0; v_qt_ferie := 0;
    v_nb_peage := 0; v_mt_peage := 0; v_mt_abat := 0; v_pu_km := 0;

    for v_price in
      -- Le prix unitaire du kilomètre est celui du BARÈME, celui-là même que
      -- trip_pricing() multiplie : une valeur saisie sur le trajet, absente
      -- des brouillons de recette, écrivait 000000 dans le 4T.
      select pr.*, j.distance_km, j.toll_cents, app.trip_km_unit_cents(j.id) as km_rate_cents
      from public.transport_jobs j
      cross join lateral app.trip_pricing(j.id, v_kind) pr
      where j.id = any (v_ids)
    loop
      v_pu_km   := greatest(v_pu_km, coalesce(v_price.km_rate_cents, 0));
      v_mt_abat := v_mt_abat + coalesce(v_price.abatement_cents, 0);
      if coalesce(v_price.toll_cents, 0) > 0 then
        v_nb_peage := v_nb_peage + 1;
        v_mt_peage := v_mt_peage + v_price.toll_cents;
      end if;

      if coalesce(v_price.distance_km, 0) > 0 then
        if v_price.surcharge = 'nuit' then
          v_qt_nuit := v_qt_nuit + 1;
          if v_price.distance_km < coalesce(v_price.solo_threshold_km, 30)
            then v_km_u_inf := v_km_u_inf + v_price.distance_km;
            else v_km_u_sup := v_km_u_sup + v_price.distance_km; end if;
        elsif v_price.surcharge = 'ferie' then
          v_qt_ferie := v_qt_ferie + 1;
          if v_price.distance_km < coalesce(v_price.solo_threshold_km, 30)
            then v_km_f_inf := v_km_f_inf + v_price.distance_km;
            else v_km_f_sup := v_km_f_sup + v_price.distance_km; end if;
        else
          if v_price.distance_km < coalesce(v_price.solo_threshold_km, 30)
            then v_km_n_inf := v_km_n_inf + v_price.distance_km;
            else v_km_n_sup := v_km_n_sup + v_price.distance_km; end if;
        end if;
      end if;
    end loop;

    v_rec := app.b2_record('4T');
    v_rec := app.b2_stamp(v_rec, '4T', v_ps, v_nir, v_fact);
    v_rec := app.b2_set(v_rec, '4T', 'sequence', '1');
    -- Nouvelle convention : le 4T ne porte plus aucune valeur. Annexe 29 à la
    -- norme B2 TA (Taxis), 21/07/2021 : série, hospitalisation, longue distance
    -- et type de forfait à 0, positions 51 à 123 à zéro ; CDC taxis NC § 3.3.3,
    -- règle 4T_001 ; Annexe 30 du 26/09/2025 : 4T tout à zéro. Le forfait, les
    -- kilomètres, les suppléments et les péages sont portés par le 4A et les
    -- types 4 (FX1/FX2, KXN, SX1, PEA, TMR) ; app.b2_record a déjà mis à zéro
    -- toutes les zones numériques du 4T.
    v_n := v_n + 1; v_nb_actes := v_nb_actes + 1;
    return query select v_n, '4T'::text, v_rec;

    -- --- Type 4U : un enregistrement par trajet ----------------------------
    v_seq := 0;
    for v_job in
      select j.*, d.last_name as driver_last, d.first_name as driver_first,
             ve.registration, pr.surcharge, pr.abatement_pct,
             pr.abatement_cents, pr.billable_km
      from public.transport_jobs j
      left join public.drivers d  on d.id  = j.driver_id
      left join public.vehicles ve on ve.id = j.vehicle_id
      cross join lateral app.trip_pricing(j.id, v_kind) pr
      where j.id = any (v_ids)
      order by coalesce(j.departure_at, j.scheduled_at)
    loop
      v_seq := v_seq + 1;
      v_rec := app.b2_record('4U');
      v_rec := app.b2_stamp(v_rec, '4U', v_ps, v_nir, v_fact);
      v_rec := app.b2_set(v_rec, '4U', 'sequence', v_seq::text);
      v_rec := app.b2_set(v_rec, '4U', 'date_depart',
        to_char(coalesce(v_job.departure_at, v_job.scheduled_at) at time zone v_tz, 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4U', 'heure_depart',
        to_char(coalesce(v_job.departure_at, v_job.scheduled_at) at time zone v_tz, 'HH24MI'));
      -- Le code commune se scinde : deux caractères de département, trois de
      -- commune. Un code INSEE écrit d'un bloc déborderait sur le suivant.
      v_rec := app.b2_set(v_rec, '4U', 'departement_depart',
                          substring(coalesce(v_job.origin_insee, '') from 1 for 2));
      v_rec := app.b2_set(v_rec, '4U', 'commune_depart',
                          substring(coalesce(v_job.origin_insee, '') from 3 for 3));
      v_rec := app.b2_set(v_rec, '4U', 'immatriculation', upper(coalesce(v_job.registration, '')));
      v_rec := app.b2_set(v_rec, '4U', 'nom_conducteur',
                          upper(substring(coalesce(v_job.driver_last, '') from 1 for 8)));
      v_rec := app.b2_set(v_rec, '4U', 'prenom_conducteur',
                          upper(substring(coalesce(v_job.driver_first, '') from 1 for 3)));
      if v_job.arrival_at is not null then
        v_rec := app.b2_set(v_rec, '4U', 'date_arrivee',
                            to_char(v_job.arrival_at at time zone v_tz, 'YYMMDD'));
        v_rec := app.b2_set(v_rec, '4U', 'heure_arrivee',
                            to_char(v_job.arrival_at at time zone v_tz, 'HH24MI'));
      end if;
      v_rec := app.b2_set(v_rec, '4U', 'lieu_arrivee', coalesce(v_job.destination_insee, ''));
      v_rec := app.b2_set(v_rec, '4U', 'nombre_malades', coalesce(v_job.passenger_count, 1)::text);
      -- % et montant d'abattement (101-108), km facturés (109-112) : 00 / 000000 /
      -- 0000 pour les taxis (Annexe 29, 21/07/2021 ; Annexe 30). L'abattement et
      -- les kilomètres sont portés par les types 4 (AB*, KXN) ; app.b2_record a
      -- déjà mis ces zones à zéro.
      -- Son absence entraîne un rejet systématique côté Assurance Maladie.
      v_rec := app.b2_set(v_rec, '4U', 'distance_reelle', round(coalesce(v_job.distance_km, 0))::text);
      -- Niveau de certification (118) et indicateur de période (125) : facultatifs
      -- et « Blanc » pour les taxis (Annexe 29, 21/07/2021 ; Annexe 30) — le
      -- gabarit les déclare alphanumériques, app.b2_record les laisse à blanc. La
      -- nuit et le férié sont déclarés par les traceurs NXN et NXF.
      v_n := v_n + 1; v_nb_actes := v_nb_actes + 1;
      return query select v_n, '4U'::text, v_rec;
    end loop;

    -- --- Type 4 : les actes tarifants, hors forfait ------------------------
    for v_line in
      select * from public.invoice_lines l
      where l.invoice_id = v_invoice.id and l.code <> 'fx' and l.base_cents > 0
      order by case l.code when 'kxn' then 1 when 'sx1' then 2
                           when 'pea' then 3 else 4 end
    loop
      v_rec := app.b2_record('4');
      v_rec := app.b2_stamp(v_rec, '4', v_ps, v_nir, v_fact);
      v_rec := app.b2_set(v_rec, '4', 'numero_executant', v_ps);
      -- Zones numériques non servies (pas de salarié) : zéros, norme § 27.
      v_rec := app.b2_set(v_rec, '4', 'zone_tarif_executant', '0');
      v_rec := app.b2_set(v_rec, '4', 'specialite_executant', '0');
      -- Séquence : « toujours à zéro » (norme, type 4, 37-38).
      v_rec := app.b2_set(v_rec, '4', 'sequence', '0');
      -- Code lieu (121) : « Transports : valeur 1 » (norme B2, type 4).
      v_rec := app.b2_set(v_rec, '4', 'code_lieu', '1');
      v_rec := app.b2_set(v_rec, '4', 'date_acte', to_char(v_first, 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4', 'code_acte', upper(v_line.code::text));
      -- La quantité de TMR est le nombre de trajets TPMR ; les autres valent 1.
      v_rec := app.b2_set(v_rec, '4', 'quantite',
        case when v_line.code = 'tmr'
             then (select count(*) from public.transport_jobs j
                    where j.id = any (v_ids) and j.is_tpmr)::text
             else '1' end);
      v_rec := app.b2_set(v_rec, '4', 'coefficient', '100');
      v_rec := app.b2_set(v_rec, '4', 'denombrement', v_trips::text);
      -- CDC § 6.5 : le prix unitaire du TMR est le TARIF TPMR (quantité = nombre de trajets TPMR),
      -- celui des autres actes tarifants la base de l'acte.
      v_rec := app.b2_set(v_rec, '4', 'prix_unitaire',
        case when v_line.code = 'tmr'
             then (v_line.base_cents / greatest((select count(*) from public.transport_jobs j
                                                  where j.id = any (v_ids) and j.is_tpmr), 1))::text
             else v_line.base_cents::text end);
      v_rec := app.b2_set(v_rec, '4', 'base_remboursement', v_line.base_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'taux_remboursement', v_rate::text);
      v_rec := app.b2_set(v_rec, '4', 'montant_amc', coalesce(v_line.amc_cents, 0)::text);
      v_rec := app.b2_set(v_rec, '4', 'montant_amo', v_line.organisme_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'depense', v_line.base_cents::text);
      -- Acte non soumis à accord préalable (cf. 4A) : code 9, date 44-49 vide.
      v_rec := app.b2_set(v_rec, '4', 'code_accord_prealable', '9');
      -- Type 4 (acte tarifant) = ligne acte : type 5 ET type 6.
      v_n := v_n + 1; v_nb_actes := v_nb_actes + 1; v_nb_lignes_actes := v_nb_lignes_actes + 1;
      return query select v_n, '4'::text, v_rec;
    end loop;

    -- --- Type 4 : les actes traceurs ---------------------------------------
    -- Ils ne portent aucun montant : ils déclarent une situation — nuit, férié,
    -- abattement, TPMR, retour à vide — dans l'ordre imposé par l'Annexe 10.
    for v_tracer in select * from public.b2_tracer_acts(v_invoice.id) order by rank
    loop
      v_rec := app.b2_record('4');
      v_rec := app.b2_stamp(v_rec, '4', v_ps, v_nir, v_fact);
      v_rec := app.b2_set(v_rec, '4', 'numero_executant', v_ps);
      -- Zones numériques non servies (pas de salarié) : zéros, norme § 27.
      v_rec := app.b2_set(v_rec, '4', 'zone_tarif_executant', '0');
      v_rec := app.b2_set(v_rec, '4', 'specialite_executant', '0');
      -- Séquence : « toujours à zéro » (norme, type 4, 37-38).
      v_rec := app.b2_set(v_rec, '4', 'sequence', '0');
      -- Code lieu (121) : « Transports : valeur 1 » (norme B2, type 4).
      v_rec := app.b2_set(v_rec, '4', 'code_lieu', '1');
      v_rec := app.b2_set(v_rec, '4', 'date_acte', to_char(v_first, 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4', 'code_acte', v_tracer.code);
      v_rec := app.b2_set(v_rec, '4', 'quantite', v_tracer.quantity::text);
      v_rec := app.b2_set(v_rec, '4', 'coefficient', '100');
      v_rec := app.b2_set(v_rec, '4', 'denombrement', v_trips::text);
      v_rec := app.b2_set(v_rec, '4', 'base_remboursement', v_tracer.base_cents::text);
      -- Prix unitaire du traceur : 0,02 € (CDC taxis NC § 3.3.6.2), tel que le
      -- moteur l'a appliqué — base = prix × quantité dans b2_tracer_acts.
      v_rec := app.b2_set(v_rec, '4', 'prix_unitaire',
        (v_tracer.base_cents / nullif(v_tracer.quantity, 0))::text);
      v_rec := app.b2_set(v_rec, '4', 'qualificatif_depense', 'G');
      -- Acte traceur non soumis à accord préalable (cf. 4A) : code 9.
      v_rec := app.b2_set(v_rec, '4', 'code_accord_prealable', '9');
      -- Type 4 (acte traceur) = ligne acte : type 5 ET type 6.
      v_n := v_n + 1; v_nb_actes := v_nb_actes + 1; v_nb_lignes_actes := v_nb_lignes_actes + 1;
      return query select v_n, '4'::text, v_rec;
    end loop;

    -- --- Type 5 : les totaux de la facture ---------------------------------
    -- `v_amc := 0` était écrit en dur ici. Les cas 15, 15 Bis, 21 et 22
    -- concernent une bénéficiaire C2S en tiers payant AMO ET AMC : le total
    -- complémentaire sortait vide alors que la mutuelle règle bien le ticket
    -- modérateur. Il vient désormais des lignes, comme les trois autres.
    select coalesce(sum(l.base_cents), 0), coalesce(sum(l.organisme_cents), 0),
           coalesce(sum(l.insured_cents + l.amc_cents), 0), coalesce(sum(l.amc_cents), 0)
      into v_total, v_amo, v_assure, v_amc
    from public.invoice_lines l where l.invoice_id = v_invoice.id;

    v_rec := app.b2_record('5');
    v_rec := app.b2_stamp(v_rec, '5', v_ps, v_nir, v_fact);
    -- Le dénombrement porte sur TOUS les enregistrements de type 4 de la
    -- facture — 4A, 4T, 4U et 4 — puisque la norme les range sous le même
    -- type, distingués par leur seul complément en position 36.
    v_rec := app.b2_set(v_rec, '5', 'nombre_type_4', v_nb_actes::text);
    v_rec := app.b2_set(v_rec, '5', 'total_facture', v_total::text);
    v_rec := app.b2_set(v_rec, '5', 'total_amo', v_amo::text);
    -- 82-89 : participation de l'assuré AVANT l'organisme complémentaire (Annexe 30,
    -- cas 15 : 11965 = total facturé - AMO = total AMC).
    v_rec := app.b2_set(v_rec, '5', 'participation_assure', v_assure::text);
    v_rec := app.b2_set(v_rec, '5', 'total_amc', v_amc::text);
    v_n := v_n + 1; v_nb_t5 := v_nb_t5 + 1;
    return query select v_n, '5'::text, v_rec;

    v_nb_fact  := v_nb_fact + 1;
    v_sum_fact := v_sum_fact + v_total;
    v_sum_amo  := v_sum_amo + v_amo;
    v_sum_amc  := v_sum_amc + v_amc;
  end loop;

  -- === Type 6 : pied de lot ================================================
  -- Sa cohérence avec les types 5 est le premier contrôle du serveur Frontal :
  -- un écart d'un centime fait rejeter le lot entier.
  v_rec := app.b2_record('6');
  v_rec := app.b2_set(v_rec, '6', 'numero_ps', v_ps);
  v_rec := app.b2_set(v_rec, '6', 'nombre_factures', v_nb_fact::text);
  -- Lignes actes du lot = type 3, 4, 4A (norme B2 juin 2007, type 6 pos 14-17) :
  -- v_nb_lignes_actes, qui exclut le complément 4T et le détail transport 4U.
  v_rec := app.b2_set(v_rec, '6', 'nombre_lignes_actes', v_nb_lignes_actes::text);
  v_rec := app.b2_set(v_rec, '6', 'comptabilisation_type_2', v_nb_t2::text);
  v_rec := app.b2_set(v_rec, '6', 'total_type_5', v_nb_t5::text);
  v_rec := app.b2_set(v_rec, '6', 'montant_facture', v_sum_fact::text);
  v_rec := app.b2_set(v_rec, '6', 'montant_amo', v_sum_amo::text);
  v_rec := app.b2_set(v_rec, '6', 'montant_amc', v_sum_amc::text);
  v_rec := app.b2_set(v_rec, '6', 'numero_lot', v_lot);
  -- Son absence ou son erreur fait considérer les factures comme issues d'un
  -- logiciel non certifié : la zone n'est jamais laissée au hasard.
  -- ETS-DT-003 [0661] : la valeur dépend du contexte — numéro de certificat
  -- CNDA, ou raison sociale de l'éditeur tant qu'il n'y en a pas.
  v_rec := app.b2_set(v_rec, '6', 'numero_agrement', app.b2_agreement_value(v_company));
  v_n := v_n + 1;
  return query select v_n, '6'::text, v_rec;

  -- === Type 999 : fin de fichier ===========================================
  v_rec := app.b2_record('999');
  v_rec := app.b2_set(v_rec, '999', 'type_emetteur',     coalesce(v_company.b2_emitter_type, ''));
  v_rec := app.b2_set(v_rec, '999', 'numero_emetteur',
                      coalesce(nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''), v_ps));
  v_rec := app.b2_set(v_rec, '999', 'type_destinataire', coalesce(v_company.b2_recipient_type, ''));
  v_rec := app.b2_set(v_rec, '999', 'numero_destinataire',
                      app.b2_company_recipient_number(v_company));
  v_rec := app.b2_set(v_rec, '999', 'identification_fichier', v_lot);
  -- Le volume compte le 999 lui-même : c'est le nombre d'enregistrements que
  -- le destinataire doit avoir lus quand il atteint cette ligne.
  v_rec := app.b2_set(v_rec, '999', 'volume_fichier', (v_n + 1)::text);
  v_rec := app.b2_set(v_rec, '999', 'nombre_lots', '1');
  v_n := v_n + 1;
  return query select v_n, '999'::text, v_rec;
end
$function$
;
