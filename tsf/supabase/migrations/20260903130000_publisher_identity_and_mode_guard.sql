-- =============================================================================
-- 20260903130000_publisher_identity_and_mode_guard
-- L'identité de l'éditeur entre dans le fichier, et la bibliothèque de cas
-- CNDA cesse d'être accessible en production.
-- Rollback : supabase/rollback/20260903130000_publisher_identity_and_mode_guard.sql
--
-- TROIS POINTS QUI TIENNENT À L'IDENTITÉ ET AU MODE
--
-- 1. LA ZONE MESSAGE DU TYPE 000
--
-- Deux documents en attendent des choses différentes, et toutes deux tiennent
-- dans les trente-sept caractères disponibles.
--
-- Le volet technique du cahier CNDA § 1.2.4 y veut le nom du logiciel et son
-- numéro de version — c'est notre « TSF 1.0 », et ETS-DT-003 [00092] dit la
-- même chose. VALID-PTV-001 § 6.4 y ajoute, pour la campagne de chiffrement,
-- « votre nom d'éditeur » : c'est par cette zone que le service Validation
-- reconnaît nos flux parmi ceux de tous les éditeurs en campagne.
--
-- La zone se compose donc des deux, et `b2_software_name` garde exactement le
-- sens qu'il avait.
--
-- 2. LE NUMÉRO D'AGRÉMENT DU TYPE 6
--
-- ETS-DT-003 [0661] fait dépendre la valeur du contexte : « n° de certificat
-- attribué par le CNDA » pour un logiciel certifié, sinon « les 12 premiers
-- caractères de la raison sociale de l'éditeur pour les Cliniques Privées et
-- les autres PS », de préférence en majuscules.
--
-- Trois valeurs valides, donc, selon le moment : la recette CNDA impose
-- « TESTCNDA0100 » par consigne du cahier, la période antérieure à la
-- certification veut la raison sociale, et l'après-certification le numéro de
-- certificat. Rien ne disait laquelle s'appliquait quand ; c'est désormais
-- dérivé, et non plus saisi.
--
-- 3. LA BIBLIOTHÈQUE DE CAS EN PRODUCTION
--
-- La garde unique de `cnda_case_draft()` refusait le mode examen. Elle ne
-- regardait pas `b2_test_mode`. Or `cnda_mode` a pour défaut « preexamen » :
-- TOUTE société, y compris une société de production, était dans un mode
-- autorisant le préremplissage. Les scénarios de recette pouvaient donc entrer
-- dans des factures réelles.
--
-- La garde reste unique — une seule porte, une seule règle — et regarde
-- maintenant les deux.
-- =============================================================================

alter table public.companies
  add column if not exists b2_publisher_name          text not null default '',
  add column if not exists b2_cnda_certificate_number text not null default '';

do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'companies_b2_cnda_certificate_number') then
    alter table public.companies
      add constraint companies_b2_cnda_certificate_number
      check (b2_cnda_certificate_number = ''
             or length(b2_cnda_certificate_number) <= 12);
  end if;
end
$$;

comment on column public.companies.b2_publisher_name is
  'Raison sociale de l''éditeur. Entre dans la zone message du type 000 (VALID-PTV-001 § 6.4) et fournit, tronquée à douze caractères, le numéro d''agrément du type 6 tant que le CNDA n''a pas délivré de certificat (ETS-DT-003 [0661]).';
comment on column public.companies.b2_cnda_certificate_number is
  'Numéro de certificat délivré par le CNDA après vérification du logiciel. Vide tant qu''il n''a pas été délivré : c''est un état, pas un oubli.';

-- ---------------------------------------------------------------------------
-- La zone message : logiciel et éditeur, dans l'ordre où on les lit.
-- ---------------------------------------------------------------------------
create or replace function app.b2_zone_message(p_company public.companies)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when btrim(coalesce(p_company.b2_publisher_name, '')) = ''
      then coalesce(nullif(btrim(coalesce(p_company.b2_software_name, '')), ''), 'TSF')
    else coalesce(nullif(btrim(coalesce(p_company.b2_software_name, '')), ''), 'TSF')
         || ' - ' || btrim(p_company.b2_publisher_name)
  end;
$$;

comment on function app.b2_zone_message(public.companies) is
  'Zone message du type 000, positions 92 à 128 : nom du logiciel et sa version (volet technique CNDA § 1.2.4, ETS-DT-003 [00092]) puis nom de l''éditeur (VALID-PTV-001 § 6.4). Le cadrage à 37 caractères est fait par app.b2_set().';

-- ---------------------------------------------------------------------------
-- Le numéro d'agrément, dérivé du contexte.
--
-- L'ordre des cas n'est pas indifférent : le mode test l'emporte, parce que la
-- consigne du cahier CNDA est explicite et parce qu'un flux de recette ne doit
-- jamais porter une identité de production.
-- ---------------------------------------------------------------------------
create or replace function app.b2_agreement_value(p_company public.companies)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_company.b2_test_mode
      then coalesce(p_company.b2_agreement_number, '')
    when btrim(coalesce(p_company.b2_cnda_certificate_number, '')) <> ''
      then btrim(p_company.b2_cnda_certificate_number)
    else upper(left(btrim(coalesce(p_company.b2_publisher_name, '')), 12))
  end;
$$;

comment on function app.b2_agreement_value(public.companies) is
  'Numéro d''agrément ou de certificat du type 6, ETS-DT-003 [0661]. En mode test, la valeur du cahier CNDA. Sinon le numéro de certificat CNDA s''il a été délivré, à défaut les douze premiers caractères de la raison sociale de l''éditeur, en majuscules comme le document le recommande.';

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

-- ---------------------------------------------------------------------------
-- La bibliothèque de cas redevient ce qu'elle prétend être : un outil de
-- recette. Une seule porte, désormais deux conditions.
-- ---------------------------------------------------------------------------
create or replace function public.cnda_case_draft(p_case_code text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_comp     public.companies;
  v_case     public.cnda_case_library;
  v_scen     jsonb;
  v_patient  public.patients;
  v_vehicle  public.vehicles;
  v_driver   uuid;
  v_presc    uuid;
  v_fund     uuid;
  v_mutual   uuid;
  v_tp       text;
  v_trip     jsonb;
  v_trips    jsonb := '[]'::jsonb;
  v_rang     integer := 0;
  v_first    date;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  -- LA PORTE QUE LE MODE EXAMEN FERME.
  if v_comp.cnda_mode = 'examen' then
    raise exception 'pre-filled cases are refused during the conformity examination'
      using errcode = '23514', hint = 'cnda_exam_mode';
  end if;

  -- La bibliothèque est un outil de RECETTE. `cnda_mode` a pour défaut
  -- « preexamen », de sorte que le seul contrôle précédent laissait une société
  -- de production préremplir ses factures avec les scénarios du cahier. Le mode
  -- test est la seconde condition, et elle manquait.
  if not v_comp.b2_test_mode then
    raise exception 'the CNDA case library is a test-mode tool'
      using errcode = '23514', hint = 'cnda_library_test_mode_only';
  end if;

  select * into v_case from public.cnda_case_library l
  where l.case_code = btrim(coalesce(p_case_code, ''));
  if not found then
    raise exception 'unknown CNDA case %', p_case_code
      using errcode = 'P0002', hint = 'unknown_case';
  end if;
  v_scen := v_case.scenario;

  -- --- Résolution contre le référentiel de la société ---------------------
  --
  -- Un référentiel incomplet doit se DIRE. Sans cela, la saisie arriverait à
  -- l'écran avec des trous que personne ne saurait expliquer.
  select * into v_patient from public.patients p
  where p.company_id = v_company and p.first_name = (v_scen ->> 'beneficiary');
  if not found then
    raise exception 'beneficiary % is missing from the referential', v_scen ->> 'beneficiary'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  select * into v_vehicle from public.vehicles v
  where v.company_id = v_company and v.registration = (v_scen ->> 'vehicle');
  if not found then
    raise exception 'vehicle % is missing from the referential', v_scen ->> 'vehicle'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  select d.id into v_driver from public.drivers d
  where d.company_id = v_company and d.is_active order by d.created_at limit 1;
  select p.id into v_presc from public.prescribers p
  where p.company_id = v_company order by p.created_at limit 1;
  select f.id into v_fund from public.health_funds f
  where f.company_id = v_company and f.is_active order by f.created_at limit 1;

  if v_driver is null or v_presc is null or v_fund is null then
    raise exception 'the CNDA referential is incomplete (driver, prescriber or fund)'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  v_tp := v_scen ->> 'tiers_payant';
  -- La mutuelle n'est rattachée qu'en tiers payant AMC : ailleurs, elle ferait
  -- apparaître une part complémentaire que le cas ne prévoit pas.
  if v_tp = 'TP_AMO_AMC' then
    select m.id into v_mutual from public.mutuals m
    where m.company_id = v_company and m.is_active order by m.created_at limit 1;
    if v_mutual is null then
      raise exception 'this case needs a complementary insurer in the referential'
        using errcode = 'P0002', hint = 'case_referential_incomplete';
    end if;
  end if;

  -- --- Les trajets --------------------------------------------------------
  for v_trip in select * from jsonb_array_elements(v_scen -> 'transports')
  loop
    v_rang := v_rang + 1;
    if v_rang = 1 then
      v_first := (v_trip ->> 'date')::date;
    end if;

    v_trips := v_trips || jsonb_build_array(jsonb_build_object(
      'origin_address',      v_trip ->> 'origin_address',
      'destination_address', v_trip ->> 'destination_address',
      'origin_insee',        v_trip ->> 'origin_insee',
      'destination_insee',   v_trip ->> 'destination_insee',
      'origin_finess',       coalesce(v_trip ->> 'origin_finess', ''),
      'destination_finess',  coalesce(v_trip ->> 'destination_finess', ''),
      -- L'heure est locale : le cahier écrit « 10h00 », pas un instant UTC.
      'departure_at', ((v_trip ->> 'date')::date
                       + (v_trip ->> 'departure')::time)
                      at time zone coalesce(v_comp.timezone, 'Europe/Paris'),
      'arrival_at',   ((v_trip ->> 'date')::date
                       + (v_trip ->> 'arrival')::time)
                      at time zone coalesce(v_comp.timezone, 'Europe/Paris'),
      -- Le sens alterne : le patient déposé quelque part y est repris, et
      -- c'est ce qu'éprouve le contrôle de chaînage du cas NP 01.
      'direction', case when v_rang % 2 = 1 then 'aller' else 'retour' end,
      'distance_km',               (v_trip ->> 'distance_km')::numeric,
      'passenger_count',           (v_trip ->> 'passenger_count')::smallint,
      'local_supplement_codes',    v_trip -> 'supplements',
      'toll_cents',                (v_trip ->> 'toll_cents')::integer,
      'is_tpmr',                   (v_trip ->> 'is_tpmr')::boolean,
      'empty_leg_hospitalisation', (v_trip ->> 'empty_leg_hospitalisation')::boolean,
      'is_solo_long_distance',     (v_trip ->> 'is_solo_long_distance')::boolean,
      'grande_ville_eligible',     (v_trip ->> 'grande_ville_eligible')::boolean
    ));
  end loop;

  -- --- La charge utile de saisie ------------------------------------------
  return jsonb_build_object(
    'case_code', v_case.case_code,
    'label',     v_case.label,
    'note',      v_case.note,
    'payload', jsonb_build_object(
      'beneficiary', jsonb_build_object(
        'id',                v_patient.id,
        'insurance_nature',  v_scen ->> 'insurance_nature',
        'payment_center',    coalesce(nullif(v_patient.payment_center, ''), 'CNDA TESTS')
      ),
      'prescriber', jsonb_build_object('id', v_presc),
      'driver',     jsonb_build_object('id', v_driver),
      'vehicle',    jsonb_build_object('id', v_vehicle.id),
      'prescription', jsonb_build_object(
        -- Date de prescription du mémento, commune à tous les cas.
        'issued_on',      '2025-07-01',
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'health_fund_id', v_fund,
        'mutual_id',      v_mutual,
        'maternity_date', v_scen ->> 'maternity_date'
      ),
      'transports', v_trips,
      'invoice', jsonb_build_object(
        -- FX1 par défaut : le forfait Grande Ville s'impose de lui-même dès
        -- qu'un trajet y ouvre droit, le § 9.2 rangeant les montants parmi les
        -- données non forçables.
        'forfait_kind',   'fx1',
        'issued_on',      v_first,
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'advance_waiver', case v_tp
                            when 'TP_AMO_AMC' then 'totale'
                            when 'TP_AMO_SEUL' then 'partielle'
                            else 'aucune' end,
        'direct_payment', v_tp = 'HTP',
        'shared_transport_refused', (v_scen ->> 'shared_transport_refused')::boolean
      )
    )
  );
end
$$;
