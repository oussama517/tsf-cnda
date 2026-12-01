-- =============================================================================
-- 20260830160100_amc_pricing_and_flow
-- Le moteur et le générateur B2 rattrapent les trois notions ajoutées au schéma.
-- Rollback : supabase/rollback/20260830160100_amc_pricing_and_flow.sql
--
-- CE QUE CETTE MIGRATION CORRIGE
--
--   1. La PART COMPLÉMENTAIRE. `b2_flow()` écrivait `v_amc := 0` en dur, et la
--      ventilation ne connaissait que deux destinataires. Les cas 15, 15 Bis,
--      21 et 22 du cahier de test portent une bénéficiaire C2S en tiers payant
--      AMO ET AMC : le total complémentaire du type 5 et celui du type 6
--      sortaient vides.
--   2. Le FORFAIT GRANDE VILLE. Le cas 23 en dépend, et le type de forfait était
--      lu sur une case cochée par l'utilisateur — donc forçable, ce que le
--      § 9.2 du cahier des charges interdit pour un montant.
--   3. Les SUPPLÉMENTS MULTIPLES. Les cas 11, 13, 14 et 16 en portent deux ;
--      le second était perdu dès le calcul du montant.
--   4. La SPÉCIALITÉ DU PRESCRIPTEUR, zone 113-114 du type 2, que le plan
--      portait depuis l'origine sans que rien ne l'alimente.
--
-- POURQUOI LE GÉNÉRATEUR RÉAPPARAÎT EN ENTIER
--
-- `create or replace` exige le corps complet d'une fonction. Les quatre points
-- ci-dessus touchent `b2_flow()`, et les regrouper évite d'en produire quatre
-- copies successives : le dépôt en portait déjà trois, ce qui rend un `git log`
-- illisible. Le reste du corps est identique à 20260830120100.
--
-- COMMENT LA PART COMPLÉMENTAIRE EST DÉCIDÉE
--
-- Elle ne se saisit pas : elle se déduit de la dispense d'avance des frais et
-- de la présence d'une mutuelle rattachée à la prescription.
--
--   dispense TOTALE  + mutuelle  → l'AMC règle le ticket modérateur, part
--                                  assuré nulle. C'est « TP AMO/AMC » du
--                                  cahier, et le destinataire de règlement 15.
--   dispense TOTALE  sans mutuelle → personne ne peut régler le ticket
--                                  modérateur à la place de l'assuré : il le
--                                  porte, comme avant.
--   dispense PARTIELLE            → « TP AMO SEUL », destinataire 05.
--   PAIEMENT DIRECT               → « HTP », destinataire 00.
--
-- Dans les trois derniers cas la part complémentaire est nulle, et le
-- recoupement ternaire se réduit au binaire d'avant.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Le moteur de trajet : les suppléments se somment.
-- ---------------------------------------------------------------------------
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
  v_brut_f := round(v_forfait * (1 + v_majoration), 0);
  v_brut_k := round(v_km      * (1 + v_majoration), 0);
  v_brut_s := round(v_supp    * (1 + v_majoration), 0);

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
  'Tarification d''un trajet : cinq compartiments en centimes, plus les kilomètres facturés et le montant des abattements que le type 4T exige. Les suppléments forfaitaires sont sommés sur tout le tableau du trajet.';

-- ---------------------------------------------------------------------------
-- Tarification d'une facture : cinq compartiments, puis ventilation ternaire.
--
-- AMO = ARRONDI(compartiment × taux / 100). Le reste va à l'organisme
-- complémentaire s'il en existe un et que l'avance est totalement dispensée,
-- à l'assuré sinon. C'est ce qui garantit
-- `base_cents = organisme_cents + amc_cents + insured_cents` sans écart
-- d'arrondi : le reste est calculé par différence, jamais par un second
-- arrondi.
--
-- La signature change — une colonne de plus — d'où le `drop` préalable :
-- PostgreSQL refuse de remplacer une fonction dont le type de retour diffère.
-- ---------------------------------------------------------------------------
drop function if exists public.compute_invoice_pricing(uuid);

create function public.compute_invoice_pricing(p_invoice_id uuid)
returns table (
  code            public.invoice_line_code,
  base_cents      bigint,
  organisme_cents bigint,
  amc_cents       bigint,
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
  v_kind    public.invoice_forfait_kind;
  v_mutual  uuid;
  v_has_amc boolean := false;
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

  -- Le forfait Grande Ville s'impose dès qu'un trajet y ouvre droit : c'est une
  -- propriété du lieu, pas une case à cocher. Même règle que dans `b2_flow()`,
  -- sans quoi le document et le flux divergeraient.
  v_kind := case
              when exists (select 1 from public.transport_jobs j
                           where j.id = any (v_ids) and j.grande_ville_eligible)
              then 'fx2'::public.invoice_forfait_kind
              else coalesce(v_invoice.forfait_kind, 'fx1')
            end;

  for r in
    select p.* from unnest(v_ids) as x(id),
         lateral app.trip_pricing(x.id, v_kind) p
  loop
    v_forfait := v_forfait + r.forfait_cents;
    v_km      := v_km      + r.km_cents;
    v_supp    := v_supp    + r.supplement_cents;
    v_toll    := v_toll    + r.toll_cents;
    v_tpmr    := v_tpmr    + r.tpmr_cents;
  end loop;

  -- Le taux vient de la prescription, jamais d'une saisie sur la facture : le
  -- CDC range la prise en charge parmi les données non forçables. La mutuelle
  -- se lit sur la même prescription, pour la même raison.
  select pr.coverage_rate, pr.mutual_id into v_rate, v_mutual
  from public.prescriptions pr
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;
  v_rate := coalesce(v_rate, v_invoice.coverage_rate, 100);

  -- Une dispense totale sans mutuelle ne fait pas apparaître un payeur : le
  -- ticket modérateur reste à l'assuré.
  v_has_amc := v_invoice.advance_waiver = 'totale' and v_mutual is not null;

  return query
  with parts as (
    select c.code, c.base, round(c.base * v_rate / 100.0, 0)::bigint as amo
    from (
      values ('fx'::public.invoice_line_code,  v_forfait),
             ('kxn'::public.invoice_line_code, v_km),
             ('sx1'::public.invoice_line_code, v_supp),
             ('pea'::public.invoice_line_code, v_toll),
             ('tmr'::public.invoice_line_code, v_tpmr)
    ) as c(code, base)
    -- Un compartiment nul ne porte pas d'acte : le CDC ne déclenche KXN, SX1,
    -- PEA et TMR que sur un montant total non nul.
    where c.base > 0 or c.code = 'fx'
  )
  select p.code, p.base, p.amo,
         case when v_has_amc then p.base - p.amo else 0::bigint end,
         case when v_has_amc then 0::bigint else p.base - p.amo end
  from parts p;
end
$$;

comment on function public.compute_invoice_pricing(uuid) is
  'Cinq compartiments calculés depuis le barème applicable, ventilés entre AMO, organisme complémentaire et assuré. Aucune valeur saisie n''entre dans le résultat.';

revoke all on function public.compute_invoice_pricing(uuid) from public, anon;
grant execute on function public.compute_invoice_pricing(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Application du calcul aux lignes de la facture.
-- Identique à 20260829180100, à la part complémentaire près.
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

  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select p_invoice_id, v_company, c.code,
         c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(p_invoice_id) c;

  return query select * from public.invoice_lines l where l.invoice_id = p_invoice_id order by l.code;
end
$$;

revoke all on function public.apply_invoice_pricing(uuid) from public, anon;
grant execute on function public.apply_invoice_pricing(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le générateur B2, réécrit d'un bloc.
-- ---------------------------------------------------------------------------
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
  -- Compteurs de lot, alimentés au fil de l'eau pour le type 6.
  v_nb_fact  integer := 0;
  v_nb_actes integer := 0;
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
  v_rec := app.b2_set(v_rec, '000', 'numero_destinataire',
                      coalesce(v_company.b2_settings ->> 'destinataire', ''));
  -- Identification du fichier : le rang du lot suffit à le distinguer pendant
  -- les 160 jours de rétention du serveur Frontal.
  v_rec := app.b2_set(v_rec, '000', 'identification_fichier', v_lot);
  v_rec := app.b2_set(v_rec, '000', 'date_creation',
                      to_char(coalesce(v_batch.prepared_at, now()) at time zone v_tz, 'YYMMDD'));
  -- Le volet technique impose d'y porter le nom du logiciel : c'est par cette
  -- zone que le CNDA identifie les flux pendant les tests à distance.
  v_rec := app.b2_set(v_rec, '000', 'zone_message', coalesce(v_company.b2_software_name, 'TSF'));
  v_n := v_n + 1;
  return query select v_n, '000'::text, v_rec;

  -- === Type 1 : en-tête de lot =============================================
  v_rec := app.b2_record('1');
  v_rec := app.b2_set(v_rec, '1', 'numero_ps', v_ps);
  v_rec := app.b2_set(v_rec, '1', 'origine_fichier', coalesce(v_company.b2_centre_informatique, ''));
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
    v_rec := app.b2_set(v_rec, '2', 'justification_exoneration', coalesce(v_pres.exemption_code, ''));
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
      v_n := v_n + 1;
      return query select v_n, '2E'::text, v_rec;
    end if;

    -- --- Type 4A : le forfait, un seul par facture -------------------------
    select * into v_line from public.invoice_lines l
    where l.invoice_id = v_invoice.id and l.code = 'fx';

    v_rec := app.b2_record('4A');
    v_rec := app.b2_stamp(v_rec, '4A', v_ps, v_nir, v_fact);
    v_rec := app.b2_set(v_rec, '4A', 'numero_executant', v_ps);
    v_rec := app.b2_set(v_rec, '4A', 'date_acte', to_char(v_first, 'YYMMDD'));
    v_rec := app.b2_set(v_rec, '4A', 'code_acte', upper(v_kind::text));
    v_rec := app.b2_set(v_rec, '4A', 'quantite', '1');
    v_rec := app.b2_set(v_rec, '4A', 'coefficient', '100');
    -- Le dénombrement du 4A est le nombre d'enregistrements 4U qui suivent :
    -- c'est par lui que le destinataire vérifie qu'aucun trajet ne manque.
    v_rec := app.b2_set(v_rec, '4A', 'denombrement', v_trips::text);
    v_rec := app.b2_set(v_rec, '4A', 'prix_unitaire', coalesce(v_line.base_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'base_remboursement', coalesce(v_line.base_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'taux_remboursement', v_rate::text);
    v_rec := app.b2_set(v_rec, '4A', 'montant_amo', coalesce(v_line.organisme_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'depense', coalesce(v_line.base_cents, 0)::text);
    v_n := v_n + 1; v_nb_actes := v_nb_actes + 1;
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
      select pr.*, j.distance_km, j.toll_cents, j.km_rate_cents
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
    v_rec := app.b2_set(v_rec, '4T', 'transport_hospitalisation',
      case when exists (select 1 from public.transport_jobs j
                        where j.id = any (v_ids) and j.empty_leg_hospitalisation)
           then '1' else '0' end);
    v_rec := app.b2_set(v_rec, '4T', 'longue_distance',
      case when exists (select 1 from public.transport_jobs j
                        where j.id = any (v_ids) and j.is_solo_long_distance)
           then '1' else '0' end);
    v_rec := app.b2_set(v_rec, '4T', 'type_forfait',
                        case when v_kind = 'fx2' then '2' else '1' end);
    v_rec := app.b2_set(v_rec, '4T', 'pu_forfait', coalesce(v_line.base_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4T', 'quantite_forfaits', '1');
    v_rec := app.b2_set(v_rec, '4T', 'quantite_forfaits_nuit', v_qt_nuit::text);
    v_rec := app.b2_set(v_rec, '4T', 'quantite_forfaits_ferie', v_qt_ferie::text);
    v_rec := app.b2_set(v_rec, '4T', 'pu_kilometre', v_pu_km::text);
    v_rec := app.b2_set(v_rec, '4T', 'km_sans_majoration_inf', round(v_km_n_inf)::text);
    v_rec := app.b2_set(v_rec, '4T', 'km_sans_majoration_sup', round(v_km_n_sup)::text);
    v_rec := app.b2_set(v_rec, '4T', 'km_nuit_inf',  round(v_km_u_inf)::text);
    v_rec := app.b2_set(v_rec, '4T', 'km_nuit_sup',  round(v_km_u_sup)::text);
    v_rec := app.b2_set(v_rec, '4T', 'km_ferie_inf', round(v_km_f_inf)::text);
    v_rec := app.b2_set(v_rec, '4T', 'km_ferie_sup', round(v_km_f_sup)::text);
    -- Le supplément est un NUMÉRO — 01, 02 ou 03 — et non un montant libre :
    -- son tarif se déduit de la caisse de rattachement de l'ADS.
    v_rec := app.b2_set(v_rec, '4T', 'type_supplement',
      -- Le mémento numérote les suppléments « 01 », « 02 », « 03 » mais la
      -- zone ne fait qu'un caractère : c'est le rang qui s'écrit, pas le
      -- libellé. Cadré à droite, « 01 » y perdrait son 1.
      -- ZONE D'UN SEUL CARACTÈRE, ET FACTURE POUVANT EN PORTER DEUX.
      --
      -- Les cas 11, 13, 14 et 16 alignent « 01 - 03 ». La zone 93 du type 4T
      -- ne fait qu'un caractère : elle ne peut en nommer qu'un. Le plus petit
      -- code est retenu, la QUANTITÉ compte désormais tous les suppléments et
      -- le MONTANT les totalise — le calcul est donc juste même quand le
      -- libellé est incomplet.
      --
      -- Reste à confirmer contre l'Annexe 29 : le type 4T se répète-t-il par
      -- supplément, ou porte-t-il plusieurs blocs ? Tant que la réponse manque,
      -- écrire un seul code vaut mieux qu'en inventer la répétition.
      coalesce((select min(c)::integer::text
                from public.transport_jobs j,
                     lateral unnest(j.local_supplement_codes) c
                where j.id = any (v_ids)), '0'));
    v_rec := app.b2_set(v_rec, '4T', 'quantite_supplement',
      (select count(*)
       from public.transport_jobs j,
            lateral unnest(j.local_supplement_codes) c
       where j.id = any (v_ids))::text);
    v_rec := app.b2_set(v_rec, '4T', 'montant_supplement',
      coalesce((select sum(l.base_cents) from public.invoice_lines l
                where l.invoice_id = v_invoice.id and l.code = 'sx1'), 0)::text);
    v_rec := app.b2_set(v_rec, '4T', 'quantite_peage', v_nb_peage::text);
    v_rec := app.b2_set(v_rec, '4T', 'montant_peage', v_mt_peage::text);
    v_rec := app.b2_set(v_rec, '4T', 'montant_abattements', v_mt_abat::text);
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
      -- Le pourcentage et le montant viennent du moteur, jamais d'une saisie :
      -- le taux dépend du seuil de trajet seul et du nombre de patients, tous
      -- deux résolus dans le barème de la caisse de l'ADS.
      v_rec := app.b2_set(v_rec, '4U', 'pourcentage_abattement',
                          round(coalesce(v_job.abatement_pct, 0) * 100)::text);
      v_rec := app.b2_set(v_rec, '4U', 'montant_abattement',
                          coalesce(v_job.abatement_cents, 0)::text);
      -- Kilomètres facturés et distance réelle diffèrent : le forfait couvre
      -- déjà une distance minimale, seul l'au-delà se facture.
      v_rec := app.b2_set(v_rec, '4U', 'km_factures', round(coalesce(v_job.billable_km, 0))::text);
      -- Son absence entraîne un rejet systématique côté Assurance Maladie.
      v_rec := app.b2_set(v_rec, '4U', 'distance_reelle', round(coalesce(v_job.distance_km, 0))::text);
      -- Indicateur de période de réalisation, ajouté par l'annexe du
      -- 24/04/2012. LECTURE : N pour un trajet de nuit, F pour un jour férié.
      v_rec := app.b2_set(v_rec, '4U', 'indicateur_periode',
                          case v_job.surcharge when 'nuit' then 'N'
                                               when 'ferie' then 'F' else '' end);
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
      v_rec := app.b2_set(v_rec, '4', 'prix_unitaire', v_line.base_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'base_remboursement', v_line.base_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'taux_remboursement', v_rate::text);
      v_rec := app.b2_set(v_rec, '4', 'montant_amo', v_line.organisme_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'depense', v_line.base_cents::text);
      v_n := v_n + 1; v_nb_actes := v_nb_actes + 1;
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
      v_rec := app.b2_set(v_rec, '4', 'date_acte', to_char(v_first, 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4', 'code_acte', v_tracer.code);
      v_rec := app.b2_set(v_rec, '4', 'quantite', v_tracer.quantity::text);
      v_rec := app.b2_set(v_rec, '4', 'coefficient', '100');
      v_rec := app.b2_set(v_rec, '4', 'denombrement', v_trips::text);
      v_rec := app.b2_set(v_rec, '4', 'base_remboursement', v_tracer.base_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'qualificatif_depense', 'G');
      v_n := v_n + 1; v_nb_actes := v_nb_actes + 1;
      return query select v_n, '4'::text, v_rec;
    end loop;

    -- --- Type 5 : les totaux de la facture ---------------------------------
    -- `v_amc := 0` était écrit en dur ici. Les cas 15, 15 Bis, 21 et 22
    -- concernent une bénéficiaire C2S en tiers payant AMO ET AMC : le total
    -- complémentaire sortait vide alors que la mutuelle règle bien le ticket
    -- modérateur. Il vient désormais des lignes, comme les trois autres.
    select coalesce(sum(l.base_cents), 0), coalesce(sum(l.organisme_cents), 0),
           coalesce(sum(l.insured_cents), 0), coalesce(sum(l.amc_cents), 0)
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
  v_rec := app.b2_set(v_rec, '6', 'nombre_lignes_actes', v_nb_actes::text);
  v_rec := app.b2_set(v_rec, '6', 'comptabilisation_type_2', v_nb_t2::text);
  v_rec := app.b2_set(v_rec, '6', 'total_type_5', v_nb_t5::text);
  v_rec := app.b2_set(v_rec, '6', 'montant_facture', v_sum_fact::text);
  v_rec := app.b2_set(v_rec, '6', 'montant_amo', v_sum_amo::text);
  v_rec := app.b2_set(v_rec, '6', 'montant_amc', v_sum_amc::text);
  v_rec := app.b2_set(v_rec, '6', 'numero_lot', v_lot);
  -- Son absence ou son erreur fait considérer les factures comme issues d'un
  -- logiciel non certifié : la zone n'est jamais laissée au hasard.
  v_rec := app.b2_set(v_rec, '6', 'numero_agrement', coalesce(v_company.b2_agreement_number, ''));
  v_n := v_n + 1;
  return query select v_n, '6'::text, v_rec;

  -- === Type 999 : fin de fichier ===========================================
  v_rec := app.b2_record('999');
  v_rec := app.b2_set(v_rec, '999', 'type_emetteur',     coalesce(v_company.b2_emitter_type, ''));
  v_rec := app.b2_set(v_rec, '999', 'numero_emetteur',
                      coalesce(nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''), v_ps));
  v_rec := app.b2_set(v_rec, '999', 'type_destinataire', coalesce(v_company.b2_recipient_type, ''));
  v_rec := app.b2_set(v_rec, '999', 'numero_destinataire',
                      coalesce(v_company.b2_settings ->> 'destinataire', ''));
  v_rec := app.b2_set(v_rec, '999', 'identification_fichier', v_lot);
  -- Le volume compte le 999 lui-même : c'est le nombre d'enregistrements que
  -- le destinataire doit avoir lus quand il atteint cette ligne.
  v_rec := app.b2_set(v_rec, '999', 'volume_fichier', (v_n + 1)::text);
  v_rec := app.b2_set(v_rec, '999', 'nombre_lots', '1');
  v_n := v_n + 1;
  return query select v_n, '999'::text, v_rec;
end
$function$;

comment on function public.b2_flow(uuid) is
  'Enregistrements B2 d''un lot selon l''Annexe 29 (taxi). Acheminement, organisme complémentaire, forfait Grande Ville et suppléments multiples résolus par les données, jamais par une saisie.';

revoke all on function public.b2_flow(uuid) from public, anon;
grant execute on function public.b2_flow(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- L'instantané du 606b suit la part complémentaire.
--
-- Le formulaire papier n'a que trois colonnes ; le flux B2 en distingue quatre
-- parties. L'instantané sert le DOCUMENT : sa part assuré additionne donc ce
-- que règle l'assuré et ce que règle sa complémentaire, et expose la seconde à
-- part pour qu'elle reste lisible.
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
  'Charge utile figée d''une facture 606b. La part assuré y additionne assuré et complémentaire, comme l''imprime la grille du formulaire ; `amc_cents` en isole la seconde.';

revoke all on function public.b2_invoice_payload(uuid) from public, anon;
grant execute on function public.b2_invoice_payload(uuid) to authenticated, service_role;
