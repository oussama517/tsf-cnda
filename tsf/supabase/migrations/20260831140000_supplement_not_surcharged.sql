-- =============================================================================
-- 20260831140000_supplement_not_surcharged
-- Le supplément forfaitaire local cesse d'être majoré.
-- Rollback : supabase/rollback/20260831140000_supplement_not_surcharged.sql
--
-- CE QUE DIT LA CONVENTION, ET CE QUE FAISAIT LE MOTEUR
--
-- Annexe 2 de la convention-cadre du 29/07/2025 :
--
--   « Une majoration de 50 % du montant est appliquée sur l'ensemble des
--     composantes du TARIF SOCLE (forfait prise en charge et accompagnement,
--     forfait Grande Ville et tarif kilométrique) dès lors que le transport a
--     lieu […] »
--
-- L'énumération est limitative. Le supplément forfaitaire départemental est
-- institué ailleurs dans la même annexe, aux côtés du péage, du supplément
-- TPMR et du supplément DROM — aucun de ces quatre n'appartient au tarif socle.
--
-- Le moteur les traitait pourtant différemment : péage et TPMR échappaient déjà
-- à la majoration, le supplément local non. Huit cas du cahier en étaient
-- surfacturés de la moitié du supplément : 08, 09, 13, 14, 15, 16, 18 et 19.
-- Pour le cas 08, en Isère, c'est 3,56 € de trop sur 7,11 €.
--
-- CE QUI NE CHANGE PAS
--
-- L'abattement de transport partagé continue de porter sur le supplément. La
-- convention l'écrit tout aussi explicitement : il s'applique « sur la totalité
-- des composantes de la tarification, majoration nuit, dimanche et jour férié
-- incluse, mais hors frais de péage et supplément TPMR ». Le supplément local
-- n'est pas dans les exclusions ; il reste donc abattu.
--
-- Le « montant des abattements » du type 4T se déduit toujours de la différence
-- entre le brut et le net : il suit la correction sans qu'on y touche.
-- =============================================================================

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
    v_km := round(v_km * v_empty_coef, 0);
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

comment on function app.trip_pricing(uuid, public.invoice_forfait_kind) is
  'Tarification d''un trajet : cinq compartiments en centimes, plus les kilomètres facturés et le montant des abattements que le type 4T exige. La majoration ne porte que sur le tarif socle — forfait, forfait Grande Ville, kilométrique ; l''abattement porte sur tout sauf péage et TPMR.';

revoke all on function app.trip_pricing(uuid, public.invoice_forfait_kind) from public, anon;
grant execute on function app.trip_pricing(uuid, public.invoice_forfait_kind) to authenticated, service_role;
