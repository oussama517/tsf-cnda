-- =============================================================================
-- 20260829180100_pricing_engine
-- Moteur tarifaire : calcul par trajet, agrégation en cinq compartiments,
-- ventilation AMO / part assuré.
-- Rollback : supabase/rollback/20260829180100_pricing_engine.sql
--
-- Source : « Cahier des charges consolidé B2 Taxi », § 4 calcul au niveau
-- trajet, § 5 agrégation et prise en charge, § 9.2 montants non forçables.
--
-- Tous les montants sont des CENTIMES ENTIERS. Aucun flottant n'intervient :
-- les calculs intermédiaires passent par `numeric`, et chaque étape prévue par
-- le CDC est arrondie explicitement.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Jours fériés français.
--
-- La majoration « F » du formulaire vise les dimanches ET les jours fériés. Un
-- calendrier écrit en dur se périmerait ; l'algorithme de Pâques, lui, ne se
-- périme pas. L'Alsace-Moselle ajoute le Vendredi saint et le 26 décembre :
-- l'ignorer produirait des factures fausses sur trois départements.
-- ---------------------------------------------------------------------------
create or replace function app.easter_sunday(p_year integer)
returns date
language plpgsql
immutable
set search_path = ''
as $$
declare
  a int; b int; c int; d int; e int; f int; g int;
  h int; i int; k int; l int; m int; month int; day int;
begin
  -- Algorithme de Meeus / Jones / Butcher, calendrier grégorien.
  a := p_year % 19;
  b := p_year / 100;
  c := p_year % 100;
  d := b / 4;
  e := b % 4;
  f := (b + 8) / 25;
  g := (b - f + 1) / 3;
  h := (19 * a + b - d - g + 15) % 30;
  i := c / 4;
  k := c % 4;
  l := (32 + 2 * e + 2 * i - h - k) % 7;
  m := (a + 11 * h + 22 * l) / 451;
  month := (h + l - 7 * m + 114) / 31;
  day := ((h + l - 7 * m + 114) % 31) + 1;
  return make_date(p_year, month, day);
end
$$;

create or replace function app.is_french_holiday(p_day date, p_department text default null)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_easter date := app.easter_sunday(extract(year from p_day)::int);
begin
  if to_char(p_day, 'MM-DD') in ('01-01', '05-01', '05-08', '07-14', '08-15', '11-01', '11-11', '12-25') then
    return true;
  end if;
  if p_day in (v_easter + 1, v_easter + 39, v_easter + 50) then
    return true;                  -- lundi de Pâques, Ascension, lundi de Pentecôte
  end if;
  -- Concordat d'Alsace-Moselle.
  if coalesce(p_department, '') in ('57', '67', '68')
     and (p_day = v_easter - 2 or to_char(p_day, 'MM-DD') = '12-26') then
    return true;
  end if;
  return false;
end
$$;

comment on function app.is_french_holiday(date, text) is
  'Jours fériés légaux, Pâques calculée et non tabulée. Ajoute le Vendredi saint et le 26 décembre en Alsace-Moselle.';

-- ---------------------------------------------------------------------------
-- Contexte temporel d'un trajet.
--
-- Le CDC impose la « règle de majorité de durée » : un trajet est de nuit si la
-- plus grande part de sa durée tombe dans la plage de nuit. Nuit et
-- dimanche/férié ne se cumulent jamais ; le dimanche l'emporte, puisque le
-- formulaire ne prévoit qu'une case « N ou F ».
-- ---------------------------------------------------------------------------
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
  v_cursor timestamp;
  v_minutes_total integer := 0;
  v_minutes_night integer := 0;
  v_minutes_holiday integer := 0;
  v_hour numeric;
begin
  if v_end < v_start then
    v_end := v_start;
  end if;

  -- Découpage minute par minute : la règle de majorité ne se déduit pas d'une
  -- comparaison d'heures quand le trajet franchit minuit ou change de jour.
  -- Un trajet en taxi dure des dizaines de minutes, jamais des jours : le coût
  -- reste négligeable et le résultat est exact.
  v_cursor := v_start;
  while v_cursor < v_end loop
    v_minutes_total := v_minutes_total + 1;
    v_hour := extract(hour from v_cursor);
    if v_hour >= v_night_from or v_hour < v_night_to then
      v_minutes_night := v_minutes_night + 1;
    end if;
    if extract(dow from v_cursor) = 0
       or app.is_french_holiday(v_cursor::date, p_department) then
      v_minutes_holiday := v_minutes_holiday + 1;
    end if;
    v_cursor := v_cursor + interval '1 minute';
  end loop;

  -- Trajet instantané ou sans heure d'arrivée : on statue sur l'instant de
  -- départ plutôt que de renvoyer « aucune » par défaut.
  if v_minutes_total = 0 then
    v_hour := extract(hour from v_start);
    if extract(dow from v_start) = 0 or app.is_french_holiday(v_start::date, p_department) then
      return 'ferie';
    elsif v_hour >= v_night_from or v_hour < v_night_to then
      return 'nuit';
    else
      return 'aucune';
    end if;
  end if;

  if v_minutes_holiday * 2 > v_minutes_total then
    return 'ferie';
  elsif v_minutes_night * 2 > v_minutes_total then
    return 'nuit';
  else
    return 'aucune';
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- Tarification d'un trajet.
--
-- Renvoie les cinq composantes en centimes, plus le contexte retenu. Péage et
-- TPMR sont volontairement à l'écart des majorations et des abattements : le
-- CDC l'énonce explicitement (PEAGE-001 à 004, TPMR-001 à 003).
-- ---------------------------------------------------------------------------
create or replace function app.trip_pricing(
  p_transport_job_id uuid,
  p_forfait_kind     public.invoice_forfait_kind
)
returns table (
  transport_job_id uuid,
  surcharge        public.transport_surcharge,
  forfait_cents    bigint,
  km_cents         bigint,
  supplement_cents bigint,
  toll_cents       bigint,
  tpmr_cents       bigint,
  abatement_pct    numeric,
  solo_threshold_km numeric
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
    v_km := round(v_km * v_empty_coef, 0);
  end if;

  -- --- Supplément forfaitaire local ----------------------------------------
  -- Résolu par CODE depuis le barème de la caisse : un montant saisi à la main
  -- pourrait ne figurer dans aucun barème.
  if v_job.local_supplement_code is not null then
    v_supp := coalesce(
      app.tariff_cents('supplement_forfaitaire_' || v_job.local_supplement_code, v_org, v_dep, v_on), 0);
  end if;

  -- --- TPMR ----------------------------------------------------------------
  if v_job.is_tpmr then
    v_tpmr := coalesce(app.tariff_cents('tarif_tpmr', v_org, v_dep, v_on), 0);
  end if;

  -- Majoration puis abattement, arrondis au centime à chaque étape.
  v_forfait := round(round(v_forfait * (1 + v_majoration), 0) * (1 - v_abatement), 0);
  v_km      := round(round(v_km      * (1 + v_majoration), 0) * (1 - v_abatement), 0);
  v_supp    := round(round(v_supp    * (1 + v_majoration), 0) * (1 - v_abatement), 0);

  return query select
    v_job.id, v_surcharge,
    v_forfait::bigint, v_km::bigint, v_supp::bigint,
    coalesce(v_job.toll_cents, 0)::bigint, v_tpmr::bigint,
    v_abatement, v_threshold;
end
$$;

revoke all on function app.trip_pricing(uuid, public.invoice_forfait_kind) from public, anon;
grant execute on function app.trip_pricing(uuid, public.invoice_forfait_kind) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Tarification d'une facture : cinq compartiments, puis ventilation.
--
-- AMO = ARRONDI(compartiment × taux / 100). Part assuré = compartiment − AMO.
-- C'est littéralement la formule imprimée sur le 606b, et c'est ce qui garantit
-- que `base_cents = organisme_cents + insured_cents` sans écart d'arrondi.
-- ---------------------------------------------------------------------------
create or replace function public.compute_invoice_pricing(p_invoice_id uuid)
returns table (
  code            public.invoice_line_code,
  base_cents      bigint,
  organisme_cents bigint,
  insured_cents   bigint
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_invoice public.invoices;
  v_ids     uuid[];
  v_rate    numeric;
  v_forfait bigint := 0;
  v_km      bigint := 0;
  v_supp    bigint := 0;
  v_toll    bigint := 0;
  v_tpmr    bigint := 0;
  r         record;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);
  if cardinality(v_ids) = 0 then
    return;
  end if;

  for r in
    select p.* from unnest(v_ids) as x(id),
         lateral app.trip_pricing(x.id, coalesce(v_invoice.forfait_kind, 'fx1')) p
  loop
    v_forfait := v_forfait + r.forfait_cents;
    v_km      := v_km      + r.km_cents;
    v_supp    := v_supp    + r.supplement_cents;
    v_toll    := v_toll    + r.toll_cents;
    v_tpmr    := v_tpmr    + r.tpmr_cents;
  end loop;

  -- Le taux vient de la prescription, jamais d'une saisie sur la facture : le
  -- CDC range la prise en charge parmi les données non forçables.
  select pr.coverage_rate into v_rate
  from public.prescriptions pr
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;
  v_rate := coalesce(v_rate, v_invoice.coverage_rate, 100);

  return query
  select c.code, c.base, round(c.base * v_rate / 100.0, 0)::bigint,
         c.base - round(c.base * v_rate / 100.0, 0)::bigint
  from (
    values ('fx'::public.invoice_line_code,  v_forfait),
           ('kxn'::public.invoice_line_code, v_km),
           ('sx1'::public.invoice_line_code, v_supp),
           ('pea'::public.invoice_line_code, v_toll),
           ('tmr'::public.invoice_line_code, v_tpmr)
  ) as c(code, base)
  -- Un compartiment nul ne porte pas d'acte : le CDC ne déclenche KXN, SX1,
  -- PEA et TMR que sur un montant total non nul.
  where c.base > 0 or c.code = 'fx';
end
$$;

comment on function public.compute_invoice_pricing(uuid) is
  'Cinq compartiments calculés depuis le barème applicable. Aucune valeur saisie n''entre dans le résultat.';

revoke all on function public.compute_invoice_pricing(uuid) from public, anon;
grant execute on function public.compute_invoice_pricing(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Application du calcul aux lignes de la facture.
--
-- SECURITY DEFINER : c'est le moteur, et lui seul, qui doit pouvoir écrire des
-- montants. L'utilisateur conserve le droit d'écrire dans `invoice_lines` pour
-- les factures libres et l'existant, mais le contrôle de complétude refusera
-- toute facture dont les lignes divergent du barème — ce qui rend le forçage
-- sans effet, comme l'exige le § 9.2 du CDC.
-- ---------------------------------------------------------------------------
create or replace function public.apply_invoice_pricing(p_invoice_id uuid)
returns setof public.invoice_lines
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_invoice public.invoices;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_invoice from public.invoices i
  where i.id = p_invoice_id and i.company_id = v_company;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;
  if v_invoice.validated_at is not null then
    raise exception 'a validated invoice is immutable'
      using errcode = '23514', hint = 'invoice_frozen';
  end if;

  delete from public.invoice_lines l where l.invoice_id = p_invoice_id;

  insert into public.invoice_lines (invoice_id, company_id, code, base_cents, organisme_cents, insured_cents)
  select p_invoice_id, v_company, c.code, c.base_cents, c.organisme_cents, c.insured_cents
  from public.compute_invoice_pricing(p_invoice_id) c;

  return query select * from public.invoice_lines l where l.invoice_id = p_invoice_id order by l.code;
end
$$;

revoke all on function public.apply_invoice_pricing(uuid) from public, anon;
grant execute on function public.apply_invoice_pricing(uuid) to authenticated, service_role;
