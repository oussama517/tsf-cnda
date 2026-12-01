-- =============================================================================
-- 20260918110000_tarif_km_et_606b_depuis_le_moteur
-- Le tarif kilométrique du type 4T, et la majoration, le forfait et le tarif
-- kilométrique du 606b, viennent désormais du moteur tarifaire.
-- Rollback : supabase/rollback/20260918110000_tarif_km_et_606b_depuis_le_moteur.sql
--
-- L'ANOMALIE
--
-- Les onze fichiers transmis au CNDA les 18/09/2026 portent tous 000000 en
-- « prix unitaire du kilomètre » (type 4T, position 63, longueur 6). Le montant
-- facturé est juste : trip_pricing() multiplie bien les kilomètres par le
-- tarif du barème. Mais le sérialiseur lisait le prix unitaire dans
-- transport_jobs.km_rate_cents — une colonne que seule la saisie manuelle d'un
-- brouillon remplit, et qu'un trajet préparé depuis la bibliothèque de cas,
-- tarifé par le moteur, laisse vide.
--
-- Même cause dans la charge utile du 606b : majoration lue dans
-- transport_jobs.surcharge_kind (« aucune » pour le trajet de 20 h du cas 19,
-- que le moteur majore de nuit) et forfait lu dans invoices.forfait_kind (FX1
-- pour le cas 23, que le flux B2 a transmis en FX2 au titre du forfait Grande
-- Ville).
--
-- LA CORRECTION
--
--   · app.trip_km_unit_cents(trajet) rend le tarif kilométrique du barème,
--     résolu exactement comme dans trip_pricing() : organisme et département
--     d'ADS du véhicule, date de prise en charge dans le fuseau de la société.
--   · b2_flow() — recopiée de 20260903130000_publisher_identity_and_mode_guard,
--     une seule ligne change — écrit ce tarif dans le 4T.
--   · b2_invoice_payload() — recopiée de 20260830160100_amc_pricing_and_flow —
--     rend la majoration du moteur, le tarif du barème et le forfait effectif.
--
-- CE QUI NE CHANGE PAS
--
-- Aucune table, aucune donnée. Les fichiers déjà construits sont stockés dans
-- transmission_files et ne se régénèrent pas : les onze flux transmis restent
-- ce qu'ils sont, et aucun lot n'est rejoué. Les instantanés de validation
-- (b2_invoice_snapshots) sont immuables et restent tels quels. trip_pricing()
-- n'est pas touchée : les montants ne bougent pas d'un centime.
-- =============================================================================

create or replace function app.trip_km_unit_cents(p_transport_job_id uuid)
returns bigint
language sql
stable
set search_path = ''
as $$
  -- Même résolution que trip_pricing() : le test 44 vérifie que le montant
  -- kilométrique qu'elle calcule est bien ce tarif multiplié par les
  -- kilomètres facturés.
  select app.tariff_cents(
           'tarif_km',
           v.ads_local_organisme,
           v.ads_department,
           (coalesce(j.departure_at, j.scheduled_at)
              at time zone coalesce(c.timezone, 'Europe/Paris'))::date)
  from public.transport_jobs j
  left join public.companies c on c.id = j.company_id
  left join public.vehicles v on v.id = j.vehicle_id
  where j.id = p_transport_job_id
$$;

comment on function app.trip_km_unit_cents(uuid) is
  'Tarif kilométrique du barème applicable à un trajet, en centimes, résolu comme dans trip_pricing() : c''est le prix unitaire du kilomètre du type 4T et du 606b.';

revoke all on function app.trip_km_unit_cents(uuid) from public, anon;
grant execute on function app.trip_km_unit_cents(uuid) to authenticated, service_role;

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
$function$;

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
               j.shared_discount_percent, j.empty_leg_hospitalisation,
               app.trip_km_unit_cents(j.id) as km_rate_cents,
               j.local_supplement_code, j.local_supplement_cents,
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
  'Charge utile d''une facture 606b. Forfait, majoration et tarif kilométrique y sont ceux du moteur, par les mêmes règles que le flux B2. La part assuré additionne assuré et complémentaire, comme l''imprime la grille du formulaire ; `amc_cents` en isole la seconde.';
