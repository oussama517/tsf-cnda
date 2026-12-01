-- =============================================================================
-- 20261130100000_correctifs_cr_30_11_kxn_arrondi_et_tpr
-- CR de pré-examen CNDA du 30/11/2026 (dossier 2350) : corrections des flux B2.
-- Rollback : supabase/rollback/20261130100000_correctifs_cr_30_11_kxn_arrondi_et_tpr.sql
--
--  1. T4 KXN « le prix unitaire est erroné » (cas 9, 13, 14, 15, 16, 18, 19).
--     Le coefficient à vide et la majoration nuit / dimanche / jour férié s'appliquent au PRIX
--     UNITAIRE du km, arrondi au centime à chaque étape, avant multiplication par les km
--     facturables (distance - distance couverte par le forfait), puis abattement sur le total.
--     Ancien calcul : la majoration portait sur le total km, arrondi une seule fois, d'où
--     des écarts de 0,30 à 0,60 € dès qu'un retour à vide cumule avec nuit ou férié.
--     Vérifié sur l'Annexe 30 : cas 4 (95,58), 8 (63,18), 9 (79,17), 11 (59,84), 13 (51,46)
--     et 14 (135,64) ; voir supabase/tests/30_cnda_kxn_arrondi_et_tpr.sql.
--  2. T4 TPR (cas 19, 2 trajets) : « la quantité d'actes et la base de remboursement sont
--     erronées ». Le traceur TPR est unique : quantité 1, base 0,02 € ; le nombre de trajets
--     passe uniquement par le dénombrement (Annexe 30, « TP CONTRE TP CAS 3 »).
--     Les autres traceurs (NXN, NXF, AB*, RX1) gardent quantité = n et base = 2 n.
--
-- Les flux déjà générés ne changent pas : il faut régénérer les cas 9, 13, 14, 15, 16, 18 et 19
-- (nouveaux lots). Le T1 positions 11-16 est déjà à blanc depuis 20261125100000.
-- =============================================================================

-- Prix unitaire du km après coefficient à vide puis majoration, arrondi au centime à chaque étape.
create or replace function app.km_unit_price_cents(
  p_rate        numeric,   -- tarif km de base, en centimes (122 = 1,22 EUR)
  p_empty_coef  numeric,   -- coefficient aller/retour à vide (0, 0.25 ou 0.5)
  p_majoration  numeric    -- majoration nuit ou dimanche/jour férié (0 ou 0.5)
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select round(
           round(p_rate * (1 + coalesce(p_empty_coef, 0)), 0)
           * (1 + coalesce(p_majoration, 0)),
         0);
$$;

comment on function app.km_unit_price_cents(numeric, numeric, numeric) is
  'Prix unitaire du km en centimes : tarif x (1 + coef. à vide) arrondi, x (1 + majoration) arrondi. Annexe 30.';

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
  v_empty_coef numeric := 0;
  v_unit      numeric;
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
  -- Prix unitaire du km : le coefficient aller/retour à vide puis la majoration nuit
  -- ou dimanche/jour férié s'appliquent au PRIX UNITAIRE, arrondi au centime à chaque étape
  -- (Annexe 30, cas 9, 13 et 14 ; CR CNDA du 30/11/2026, « T4 - KXN : le prix unitaire est
  -- erroné »). Les kilomètres facturables se multiplient ensuite par ce prix arrondi.
  --
  -- Aller ou retour à vide lié à une hospitalisation : coefficient réduit,
  -- différent avant et après le seuil kilométrique.
  if v_job.empty_leg_hospitalisation then
    if coalesce(v_job.distance_km, 0) >= coalesce(app.tariff_numeric('vide_seuil_km', v_org, v_dep, v_on), 50) then
      v_empty_coef := coalesce(app.tariff_numeric('vide_coefficient_apres_seuil', v_org, v_dep, v_on), 1);
    else
      v_empty_coef := coalesce(app.tariff_numeric('vide_coefficient_avant_seuil', v_org, v_dep, v_on), 1);
    end if;
  end if;
  v_unit := app.km_unit_price_cents(v_km_rate, v_empty_coef, v_majoration);
  v_km   := v_billable * v_unit;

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
  -- La majoration du km est déjà portée par le prix unitaire (v_unit) : elle n'est pas rappliquée.
  v_brut_k := round(v_km, 0);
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

create or replace function public.b2_tracer_acts(p_invoice_id uuid)
returns table (
  code       text,
  quantity   integer,
  base_cents bigint,
  rank       integer
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  c_unit_cents constant bigint := 2;   -- 0,02 € imposé par le CDC
  v_invoice public.invoices;
  v_ids     uuid[];
  v_night   integer := 0;
  v_holiday integer := 0;
  v_ab0     integer := 0;
  v_ab2     integer := 0;
  v_ab3     integer := 0;
  v_ab4     integer := 0;
  v_rx1     integer := 0;
  v_refused boolean := false;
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
    select j.id, j.passenger_count, j.is_solo_long_distance, j.empty_leg_hospitalisation,
           p.surcharge
    from public.transport_jobs j
    join lateral app.trip_pricing(j.id, coalesce(v_invoice.forfait_kind, 'fx1')) p on true
    where j.id = any (v_ids)
  loop
    if r.surcharge = 'nuit'  then v_night   := v_night + 1;   end if;
    if r.surcharge = 'ferie' then v_holiday := v_holiday + 1; end if;
    if r.empty_leg_hospitalisation then v_rx1 := v_rx1 + 1;   end if;

    -- « Pour un trajet partagé avec segment seul ≥ seuil, seul AB0 porte
    -- l'information : ne pas ajouter AB2/AB3/AB4 pour ce trajet. »
    if r.is_solo_long_distance then
      v_ab0 := v_ab0 + 1;
    elsif r.passenger_count >= 4 then
      v_ab4 := v_ab4 + 1;
    elsif r.passenger_count = 3 then
      v_ab3 := v_ab3 + 1;
    elsif r.passenger_count = 2 then
      v_ab2 := v_ab2 + 1;
    end if;
  end loop;

  -- Le refus du transport partagé se déclare à la fin de la course. Il rend la
  -- facture hors tiers payant et exclut tout acte AB*.
  select bool_or(a.shared_transport_refused) into v_refused
  from public.transport_attestations a
  where a.transport_job_id = any (v_ids);
  v_refused := coalesce(v_refused, v_invoice.shared_transport_refused);

  if v_refused then
    v_ab0 := 0; v_ab2 := 0; v_ab3 := 0; v_ab4 := 0;
  end if;

  -- Ordre imposé : NXN, NXF, AB0, AB2, AB3, AB4, RX1, puis TPR en dernier.
  -- TPR : UNE seule occurrence (quantité 1, base 0,02 €) ; le nombre de trajets est porté
  -- par le dénombrement (Annexe 30, « TP CONTRE TP CAS 3 » : 01 / 000100 / 02 / 0000002 / 0000002).
  return query
  select t.code, t.quantity,
         (c_unit_cents * t.quantity)::bigint,
         t.rank
  from (
    values ('NXN', v_night,   1),
           ('NXF', v_holiday, 2),
           ('AB0', v_ab0,     3),
           ('AB2', v_ab2,     4),
           ('AB3', v_ab3,     5),
           ('AB4', v_ab4,     6),
           ('RX1', v_rx1,     7),
           ('TPR', case when v_refused then 1 else 0 end,   8)
  ) as t(code, quantity, rank)
  where t.quantity > 0
  order by t.rank;
end
$$;
