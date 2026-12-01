-- =============================================================================
-- 20260928120000_type6_compteurs_lignes_actes_et_type2
-- Pied de lot (type 6) : compteurs « nombre de lignes actes » et
-- « comptabilisation des enregistrements de type 2 » remis conformes à la norme.
-- Rollback : supabase/rollback/20260928120000_type6_compteurs_lignes_actes_et_type2.sql
--
-- POURQUOI CE LOT
--
-- Le flux témoin corrigé LOT-2026-027 (facture F-2026-029) a été traité par le
-- central du CNDA le 28/09/2026 de façon standard — l'en-tête est donc bon — et
-- a reçu un RSP de REJET (type 900) portant deux motifs, sur le pied de lot :
--
--   « NB DE LIGNES ACTES LOT ERRONE »   (type 6, pos 14-17)
--   « NB D ENREGS DE TYPE  2  ERRONE »  (type 6, pos 18-21)
--
-- La norme B2 juin 2007 (cahier des charges, page 117, TYPE 6 : FIN LOT) définit :
--   pos 14-17 « Nombre de lignes actes »            : enreg. de type 3, 4, 4A.
--   pos 18-21 « Comptabilisation des enreg. type 2 »: type 2, 2A, 2B, 2C, 2E,
--                                                     2M, 2P, 2S si présents.
-- et, au TYPE 5 (page 112, pos 39-41) : « Nombre d'enregistrements de type 4
-- quel que soit le complément de type ».
--
-- Le générateur écrivait le MÊME compteur (tous les type 4 : 4A + 4T + 4U) dans
-- le type 5 ET dans le type 6, et ne comptait que le type 2 de base (le 2E était
-- omis). D'où le rejet : lignes actes déclarées 3 au lieu de 1 (4T et 4U sont un
-- complément et un détail transport, pas des lignes actes), et type 2 déclaré 1
-- au lieu de 2 (le 2E n'était pas compté).
--
-- CORRECTIONS (public.b2_flow) :
--   - type 5 « nombre_type_4 »         : inchangé — tous les type 4 (v_nb_actes).
--   - type 6 « nombre_lignes_actes »   : nouveau compteur v_nb_lignes_actes,
--                                        seulement type 4 et 4A (ni 4T ni 4U).
--   - type 6 « comptabilisation_type_2 »: v_nb_t2 inclut désormais le 2E (et
--                                        toute la famille type 2).
--
-- Le préflight (public.b2_file_preflight) est aligné : lignes actes = 4/4A,
-- et un nouveau contrôle vérifie la comptabilisation type 2 (famille complète).
--
-- PORTÉE. Remplacement de deux FONCTIONS (create or replace), aucune structure,
-- aucune donnée, aucun reset. N'affecte que le calcul des compteurs du pied de
-- lot ; le contenu des factures et l'en-tête (types 000/1) sont inchangés.
-- =============================================================================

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
      v_rec := app.b2_set(v_rec, '4', 'date_acte', to_char(v_first, 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4', 'code_acte', v_tracer.code);
      v_rec := app.b2_set(v_rec, '4', 'quantite', v_tracer.quantity::text);
      v_rec := app.b2_set(v_rec, '4', 'coefficient', '100');
      v_rec := app.b2_set(v_rec, '4', 'denombrement', v_trips::text);
      v_rec := app.b2_set(v_rec, '4', 'base_remboursement', v_tracer.base_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'qualificatif_depense', 'G');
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

CREATE OR REPLACE FUNCTION public.b2_file_preflight(p_batch_id uuid)
 RETURNS TABLE(code text, severity text, message text)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_company uuid := app.current_company_id();
  v_comp    public.companies;
  v_batch   public.transmission_batches;
  v_file    public.transmission_files;
  v_lines   text[];
  v_types   text[];
  v_n       integer;
  v_head    text;
  v_foot    text;
  v_end     text;
  v_nb_t2   integer;
  v_nb_t5   integer;
  v_nb_actes integer;
  v_sum_t5  bigint;
  v_declared bigint;
  v_gaps    integer;
  v_lot     text;
  -- Compteurs PAR LOT. Les compteurs de fichier ci-dessus servent aux
  -- contrôles qui portent sur le fichier entier ; ceux-ci se remettent à zéro
  -- à chaque type 1, parce qu'un pied de lot ne déclare que SON lot.
  v_lot_t2    integer := 0;
  v_lot_t2fam integer := 0;
  v_lot_t5    integer := 0;
  v_lot_actes integer := 0;
  v_lot_sum   bigint  := 0;
  v_nb_lots   integer := 0;
  i         integer;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  -- Le fichier de ce lot, qu'il en soit l'ancre ou l'un des lots portés.
  select f.* into v_file
  from public.transmission_files f
  join public.transmission_file_batches fb on fb.file_id = f.id
  where fb.batch_id = p_batch_id and fb.company_id = v_company;
  if not found then
    select * into v_file from public.transmission_files f where f.batch_id = p_batch_id;
  end if;
  if v_file.id is null then
    return query select 'file.missing', 'error',
      'Aucun fichier B2 n''a été produit pour ce lot : il n''y a rien à contrôler.';
    return;
  end if;

  v_lines := string_to_array(v_file.content, E'\n');
  v_n := cardinality(v_lines);

  -- LE TYPE NE SE DEVINE PAS DEPUIS LE CONTENU.
  --
  -- `app.b2_blank()` écrit le type cadré à gauche sur trois caractères, mais la
  -- première zone de la plupart des types commence en position 2 et le
  -- recouvre : « 1 » suivi du numéro de PS ne se distingue pas de « 199 » à la
  -- lecture. Seul le générateur sait de quel type est chaque ligne, et il le
  -- déclare. On le lui demande.
  select array_agg(f.record_type order by f.line_number)
    into v_types
  from public.b2_flow_for_file(p_batch_id) f;

  if cardinality(v_types) is distinct from v_n then
    return query select 'file.out_of_sync', 'error',
      format('Le fichier conservé compte %s enregistrement(s) et le lot en produirait %s : régénérez le lot avant de transmettre.',
             v_n, coalesce(cardinality(v_types), 0));
    return;
  end if;

  -- === Structure ===========================================================
  --
  -- La largeur d'abord : un enregistrement qui ne fait pas 128 caractères
  -- décale toutes les zones qui suivent, et le fichier est rejeté en bloc sans
  -- que le message de service dise laquelle.
  for i in 1 .. v_n loop
    if length(v_lines[i]) <> 128 then
      return query select 'file.record_width', 'error',
        format('Enregistrement n° %s : %s caractères au lieu de 128.',
               i, length(v_lines[i]));
    end if;
  end loop;

  v_head := v_types[1];
  v_end  := v_types[v_n];
  v_foot := case when v_n >= 2 then v_types[v_n - 1] end;

  -- L'ordre de l'Annexe 29 : 000 → 1 → [factures] → 6 → 999.
  if v_head <> '000' then
    return query select 'file.header_missing', 'error',
      format('Le fichier doit commencer par un enregistrement 000, il commence par « %s ».', v_head);
  end if;
  if v_end <> '999' then
    return query select 'file.footer_missing', 'error',
      format('Le fichier doit finir par un enregistrement 999, il finit par « %s ».', v_end);
  end if;
  if v_n >= 2 and v_types[2] <> '1' then
    return query select 'file.batch_header_missing', 'error',
      'L''en-tête de lot (type 1) doit suivre immédiatement l''en-tête de fichier.';
  end if;
  if v_foot is distinct from '6' then
    return query select 'file.batch_footer_missing', 'error',
      'Le pied de lot (type 6) doit précéder immédiatement la fin de fichier.';
  end if;

  v_nb_t2 := (select count(*) from unnest(v_types) t where t in ('2', '2A'));
  v_nb_t5 := (select count(*) from unnest(v_types) t where t = '5');
  v_nb_actes := (select count(*) from unnest(v_types) t where t in ('4', '4A'));

  if v_nb_t2 = 0 then
    return query select 'file.no_invoice', 'error',
      'Le fichier ne contient aucune facture : un lot vide n''a rien à transmettre.';
  end if;
  if v_nb_t2 <> v_nb_t5 then
    return query select 'file.invoice_totals_mismatch', 'error',
      format('%s facture(s) déclarée(s) en type 2 pour %s total(aux) de type 5 : chaque facture doit porter le sien.',
             v_nb_t2, v_nb_t5);
  end if;

  -- === Cohérence déclarée du pied de lot ===================================
  --
  -- C'est le premier contrôle du serveur Frontal, et le plus impitoyable : un
  -- écart d'un centime entre le type 6 et la somme des types 5 fait rejeter le
  -- lot entier.
  for i in 1 .. v_n loop
    -- UN PIED DE LOT NE DÉCLARE QUE SON LOT.
    --
    -- Les compteurs se remettent à zéro à chaque en-tête. Tant qu'un fichier ne
    -- portait qu'un lot, compter sur le fichier entier revenait au même ; sur un
    -- fichier groupé, chaque pied aurait été comparé à la somme de tous.
    if v_types[i] = '1' then
      v_nb_lots   := v_nb_lots + 1;
      v_lot_t2    := 0;
      v_lot_t2fam := 0;
      v_lot_t5    := 0;
      v_lot_actes := 0;
      v_lot_sum   := 0;
    elsif v_types[i] in ('2', '2A') then
      -- Nombre de factures (type 6 pos 11-13) = type 2, 2A.
      v_lot_t2    := v_lot_t2 + 1;
      v_lot_t2fam := v_lot_t2fam + 1;
    elsif v_types[i] in ('2B', '2C', '2E', '2M', '2P', '2S') then
      -- Compléments de la famille type 2 : comptés dans la comptabilisation
      -- type 2 (type 6 pos 18-21), pas dans le nombre de factures.
      v_lot_t2fam := v_lot_t2fam + 1;
    elsif v_types[i] = '5' then
      v_lot_t5  := v_lot_t5 + 1;
      v_lot_sum := v_lot_sum
                 + coalesce(nullif(app.b2_get(v_lines[i], '5', 'total_facture'), '')::bigint, 0);
    elsif v_types[i] in ('4', '4A') then
      -- Lignes actes (type 6 pos 14-17) = type 3, 4, 4A ; ni 4T ni 4U.
      v_lot_actes := v_lot_actes + 1;
    end if;

    if v_types[i] = '6' then
      v_declared := nullif(app.b2_get(v_lines[i], '6', 'nombre_factures'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_t2 then
        return query select 'file.declared_invoice_count', 'error',
          format('Le pied du lot %s déclare %s facture(s), le lot en contient %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_t2);
      end if;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'total_type_5'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_t5 then
        return query select 'file.declared_type5_count', 'error',
          format('Le pied du lot %s déclare %s total(aux) de type 5, le lot en contient %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_t5);
      end if;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'nombre_lignes_actes'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_actes then
        return query select 'file.declared_act_count', 'error',
          format('Le pied du lot %s déclare %s ligne(s) d''actes, le lot en contient %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_actes);
      end if;

      -- Comptabilisation des enregistrements de type 2 (norme B2 juin 2007,
      -- type 6 pos 18-21 : famille 2, 2A, 2B, 2C, 2E, 2M, 2P, 2S). Le central a
      -- rejeté le lot LOT-2026-027 pour ce compteur, le 2E n'étant pas compté.
      v_declared := nullif(app.b2_get(v_lines[i], '6', 'comptabilisation_type_2'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_t2fam then
        return query select 'file.declared_type2_count', 'error',
          format('Le pied du lot %s déclare %s enregistrement(s) de type 2, le lot en contient %s (famille 2, 2A, 2B, 2C, 2E, 2M, 2P, 2S).',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_t2fam);
      end if;

      v_sum_t5 := v_lot_sum;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'montant_facture'), '')::bigint;
      if coalesce(v_declared, -1) <> v_sum_t5 then
        return query select 'file.declared_amount', 'error',
          format('Le pied du lot %s déclare %s centimes, la somme de ses factures vaut %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_sum_t5);
      end if;

      -- === Identité et environnement =====================================
      if coalesce(app.b2_get(v_lines[i], '6', 'numero_agrement'), '') = '' then
        return query select 'file.agreement_missing', 'error',
          'Le numéro d''agrément du type 6 est vide : les factures seraient tenues pour issues d''un logiciel non certifié.';
      elsif app.b2_get(v_lines[i], '6', 'numero_agrement') = 'TESTCNDA0100'
            and not v_comp.b2_test_mode then
        return query select 'file.test_agreement_in_production', 'error',
          'Le numéro générique TESTCNDA0100 ne doit jamais partir en production.';
      elsif app.b2_get(v_lines[i], '6', 'numero_agrement') <> 'TESTCNDA0100'
            and v_comp.b2_test_mode then
        return query select 'file.production_agreement_in_test', 'warning',
          'Le mode test est armé mais le fichier porte un numéro d''agrément de production.';
      end if;
    end if;

    if v_types[i] = '999' then
      v_declared := nullif(app.b2_get(v_lines[i], '999', 'volume_fichier'), '')::bigint;
      if coalesce(v_declared, -1) <> v_n then
        return query select 'file.declared_volume', 'error',
          format('La fin de fichier déclare %s enregistrement(s), le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_n);
      end if;

      -- ETS-DT-003 [99983] : nombre total de lots contenus dans le fichier.
      -- Sans lot groupé, cette zone valait toujours 1 et personne ne l'aurait
      -- vue fausse.
      v_declared := nullif(app.b2_get(v_lines[i], '999', 'nombre_lots'), '')::bigint;
      if coalesce(v_declared, -1) <> v_nb_lots then
        return query select 'file.declared_lot_count', 'error',
          format('La fin de fichier déclare %s lot(s), le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_nb_lots);
      end if;
    end if;
  end loop;

  -- Zone de message du type 000 : « Nom du logiciel et N° de version complet »
  -- (volet technique § 1.2.4). C'est par elle que le CNDA identifie les flux.
  if coalesce(app.b2_get(v_lines[1], '000', 'zone_message'), '') = '' then
    return query select 'file.software_identity_missing', 'error',
      'La zone de message du type 000 est vide : elle doit porter le nom du logiciel et son numéro de version.';
  elsif app.b2_get(v_lines[1], '000', 'zone_message') !~ '[0-9]' then
    return query select 'file.software_version_missing', 'warning',
      format('La zone de message porte « %s » : le volet technique attend le nom du logiciel SUIVI de son numéro de version.',
             app.b2_get(v_lines[1], '000', 'zone_message'));
  end if;

  if coalesce(app.b2_get(v_lines[1], '000', 'identification_fichier'), '') = '' then
    return query select 'file.identifier_missing', 'error',
      'L''identification de fichier (type 000, positions 50-55) est vide : le plan de tests du CNDA la réclame et les retours s''y rattachent.';
  end if;

  -- === Le lot ==============================================================
  --
  -- « Le serveur Frontal archive les lots reçus sur une période de 160 jours.
  --   Pendant toute cette période de rétention, il convient de faire évoluer le
  --   n° de lot à chaque transmission. »
  v_lot := coalesce(substring(v_batch.number from '[0-9]+$'), '');
  if v_lot <> '' and exists (
    select 1 from public.transmission_batches b
    where b.company_id = v_company
      and b.id <> p_batch_id
      and b.sent_at is not null
      and b.sent_at > now() - interval '160 days'
      and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
      and substring(b.number from '[0-9]+$')::bigint = v_lot::bigint
  ) then
    return query select 'batch.number_reused', 'error',
      format('Le rang de lot %s a déjà été transmis dans les 160 derniers jours : le serveur Frontal le refusera.',
             v_lot::bigint);
  end if;

  -- « Le serveur Frontal n'accepte pas les lots dont la date de création est
  --   antérieure à plus de 90 jours par rapport à leur date de transmission. »
  if v_batch.prepared_at < now() - interval '90 days' then
    return query select 'batch.too_old', 'error',
      'Ce lot a été préparé il y a plus de 90 jours : le serveur Frontal le refusera.';
  end if;

  -- === Ce qui reste à confirmer ===========================================
  select count(*) into v_gaps from public.b2_layout_gaps();
  if v_gaps > 0 then
    return query select 'layout.unconfirmed', 'warning',
      format('%s position(s) du plan B2 restent à confirmer contre la norme de juin 2007.', v_gaps);
  end if;

  return;
end
$function$
;
