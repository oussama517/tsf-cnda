-- =============================================================================
-- 20260829200200_b2_serializer_v2
-- Le flux B2 est reconstruit sur la structure réellement prescrite.
-- Rollback : supabase/rollback/20260829200200_b2_serializer_v2.sql
--
-- POURQUOI CETTE MIGRATION
--
-- `20260829200000_b2_layout_confirmed` a remplacé les seize positions déduites
-- par les 176 positions lues dans la norme. Neuf étaient fausses. Le
-- générateur écrit par-dessus l'ancien plan référence donc des clés qui
-- n'existent plus : `b2_flow()` échouait sur « unknown B2 field ». La présente
-- migration le réécrit.
--
-- CE QUE LA STRUCTURE CORRIGE, AU-DELÀ DES CLÉS
--
--   1. L'enregistrement de type 1 — en-tête de lot — était ABSENT. C'est lui
--      qui porte le numéro de lot, l'organisme destinataire, la raison sociale
--      et l'unité monétaire. Sans lui, un lot n'est pas identifiable.
--   2. Le type 6 était émis juste après le 000 avec le seul numéro d'agrément.
--      C'est en réalité le pied de lot : nombre de factures, nombre de lignes
--      d'actes, totaux facturés, part AMO, part AMC, numéro de lot. Émis vide
--      en tête, il ne comptabilisait rien.
--   3. L'ordre du taxi est celui de l'Annexe 29 :
--        000 → 1 → [ 2 → 2E → 4A → 4T → n×4U → 0..n×4 → 5 ] → 6 → 999
--      les crochets se répétant une fois par facture.
--
-- LES ZONES NUMÉRIQUES SONT REMPLIES À ZÉRO PAR DÉFAUT
--
-- La norme cadre les zones numériques à droite et les complète par des zéros ;
-- l'Annexe 29 l'écrit une seconde fois pour le taxi : « les données
-- obligatoires pour les transports mais positionnées à "0" pour les taxis
-- devront être forcées à "0" ». Un gabarit entièrement blanc laissait donc des
-- zones numériques à blanc, ce qui se rejette. `app.b2_record()` part du
-- gabarit et zérote toute zone numérique du type, en lisant le plan — aucune
-- position n'est écrite en dur. Les champs 4T propres à l'ambulance tombent
-- alors à zéro sans qu'une seule ligne de code les nomme.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Les constantes de norme cessent d'être enfouies dans le code.
--
-- Même raisonnement que pour les positions : une valeur inventée dans une
-- fonction est invisible et se corrige par un déploiement, une valeur en table
-- se relit d'un SELECT et se corrige par un UPDATE. `confirmed` distingue ce
-- que la norme fixe de ce qui reste une lecture.
-- ---------------------------------------------------------------------------
create table if not exists public.b2_field_constants (
  record_type text    not null,
  field_key   text    not null,
  value       text    not null,
  source      text    not null,
  confirmed   boolean not null default false,
  primary key (record_type, field_key),
  foreign key (record_type, field_key)
    references public.b2_field_layout (record_type, field_key) on delete cascade
);

comment on table public.b2_field_constants is
  'Valeurs constantes des zones B2. Une constante non confirmée est signalée par b2_layout_gaps(), jamais tue.';

alter table public.b2_field_constants enable row level security;
revoke all on public.b2_field_constants from public, anon, authenticated;
grant select on public.b2_field_constants to authenticated;
grant all on public.b2_field_constants to service_role;

drop policy if exists b2_field_constants_read on public.b2_field_constants;
create policy b2_field_constants_read on public.b2_field_constants
  for select to authenticated using (true);

delete from public.b2_field_constants;
insert into public.b2_field_constants (record_type, field_key, value, source, confirmed) values
  -- Confirmées par la lecture de la norme de juin 2007.
  ('000', 'application',             'B2',  'Norme B2 juin 2007, type 000', true),
  ('000', 'longueur_enregistrement', '128', 'Norme B2 juin 2007 : 128 caractères', true),
  ('1',   'unite_monetaire',         'E',   'Norme B2 juin 2007, type 1 : euro', true),
  ('999', 'application',             'B2',  'Norme B2 juin 2007, type 999', true),
  -- Lectures à confirmer : le libellé exact de ces zones n'a pas été retrouvé
  -- dans les documents disponibles. Les afficher vaut mieux que les taire.
  ('000', 'norme',                   'B2',  'Lecture à confirmer', false),
  ('000', 'version_norme',           '00',  'Lecture à confirmer', false),
  ('1',   'version_norme_utilisee',  '01',  'Lecture à confirmer', false),
  ('1',   'code_norme',              'B2',  'Lecture à confirmer', false),
  ('1',   'top_certification',       '1',   'Lecture à confirmer', false),
  ('2',   'nature_operation',        '1',   'Lecture à confirmer : 1 = facture', false);

-- ---------------------------------------------------------------------------
-- Le gabarit prêt à écrire : zones numériques à zéro, constantes appliquées.
-- ---------------------------------------------------------------------------
create or replace function app.b2_record(p_type text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_rec text := app.b2_blank(p_type);
  v_f   record;
begin
  for v_f in
    select l.field_key
    from public.b2_field_layout l
    where l.record_type = p_type and l.kind = 'N'
    order by l.start_pos
  loop
    v_rec := app.b2_set(v_rec, p_type, v_f.field_key, '0');
  end loop;

  for v_f in
    select c.field_key, c.value
    from public.b2_field_constants c
    where c.record_type = p_type
  loop
    v_rec := app.b2_set(v_rec, p_type, v_f.field_key, v_f.value);
  end loop;

  return v_rec;
end
$$;

comment on function app.b2_record(text) is
  'Gabarit B2 d''un type : 128 caractères, zones numériques à zéro, constantes de norme appliquées.';

-- ---------------------------------------------------------------------------
-- Ce qui reste à confirmer : positions ET constantes.
--
-- L'iPhone appelle déjà `b2_layout_gaps()` et en affiche le décompte. Y verser
-- les constantes non confirmées garde ce bandeau exact maintenant que plus
-- aucune position ne l'est.
-- ---------------------------------------------------------------------------
drop function if exists public.b2_layout_gaps();
create or replace function public.b2_layout_gaps()
returns table (record_type text, field_key text, start_pos integer, length integer)
language sql
stable
security invoker
set search_path = ''
as $$
  select l.record_type, l.field_key, l.start_pos, l.length
  from public.b2_field_layout l
  where not l.confirmed
  union all
  select l.record_type, l.field_key, l.start_pos, l.length
  from public.b2_field_constants c
  join public.b2_field_layout l
    on l.record_type = c.record_type and l.field_key = c.field_key
  where not c.confirmed
  order by 1, 3
$$;

revoke all on function public.b2_layout_gaps() from public, anon;
grant execute on function public.b2_layout_gaps() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Les quatre zones communes à presque tous les enregistrements.
--
-- Numéro de partenaire de santé, NIR de l'assuré, clé, numéro de facture : la
-- norme les répète sur chaque type pour que le rapprochement reste possible
-- même si un enregistrement se perd. Les écrire une fois évite dix oublis.
-- ---------------------------------------------------------------------------
create or replace function app.b2_stamp(
  p_record  text,
  p_type    text,
  p_ps      text,
  p_nir15   text,
  p_facture text
)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_rec text := p_record;
  v_nir text := regexp_replace(coalesce(p_nir15, ''), '[^0-9AB]', '', 'g');
begin
  v_rec := app.b2_set(v_rec, p_type, 'numero_ps', p_ps);
  -- Le NIR se scinde : treize caractères de matricule, deux de clé. Les deux
  -- zones sont contiguës mais distinctes, et la clé est numérique.
  v_rec := app.b2_set(v_rec, p_type, 'nir_assure', substring(v_nir from 1 for 13));
  v_rec := app.b2_set(v_rec, p_type, 'cle_nir',    substring(v_nir from 14 for 2));
  v_rec := app.b2_set(v_rec, p_type, 'numero_facture', p_facture);
  return v_rec;
end
$$;

-- ---------------------------------------------------------------------------
-- Le flux d'un lot, un enregistrement par ligne.
--
-- Rendre une ligne par enregistrement plutôt qu'un bloc opaque permet de le
-- tester et de l'inspecter position par position — ce que le CNDA demande
-- pour chaque cas de test.
-- ---------------------------------------------------------------------------
create or replace function public.b2_flow(p_batch_id uuid)
returns table (line_number integer, record_type text, content text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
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
    v_rec := app.b2_set(v_rec, '2', 'code_grand_regime',
                        coalesce(v_patient.am_grand_regime, v_company.b2_settings ->> 'regime', ''));
    v_rec := app.b2_set(v_rec, '2', 'caisse_gestionnaire',
                        coalesce(v_patient.am_caisse, v_company.b2_settings ->> 'caisse', ''));
    v_rec := app.b2_set(v_rec, '2', 'centre_gestionnaire',
                        coalesce(v_patient.am_centre, v_company.b2_settings ->> 'centre', ''));
    v_rec := app.b2_set(v_rec, '2', 'nature_piece_justificative',
                        coalesce(v_patient.rights_proof_kind, '0'));
    v_rec := app.b2_set(v_rec, '2', 'numero_prescripteur', coalesce(v_presc.am_number, ''));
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
    v_rec := app.b2_set(v_rec, '4A', 'code_acte', upper(coalesce(v_invoice.forfait_kind::text, 'fx1')));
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
      cross join lateral app.trip_pricing(j.id, coalesce(v_invoice.forfait_kind, 'fx1')) pr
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
                        case when v_invoice.forfait_kind = 'fx2' then '2' else '1' end);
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
      coalesce((select j.local_supplement_code::integer::text
                from public.transport_jobs j
                where j.id = any (v_ids) and j.local_supplement_code is not null
                  and j.local_supplement_code ~ '^[0-9]+$'
                order by coalesce(j.departure_at, j.scheduled_at) limit 1), '0'));
    v_rec := app.b2_set(v_rec, '4T', 'quantite_supplement',
      (select count(*) from public.transport_jobs j
       where j.id = any (v_ids) and j.local_supplement_code is not null)::text);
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
      cross join lateral app.trip_pricing(j.id, coalesce(v_invoice.forfait_kind, 'fx1')) pr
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
    select coalesce(sum(l.base_cents), 0), coalesce(sum(l.organisme_cents), 0),
           coalesce(sum(l.insured_cents), 0)
      into v_total, v_amo, v_assure
    from public.invoice_lines l where l.invoice_id = v_invoice.id;
    v_amc := 0;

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
$$;

comment on function public.b2_flow(uuid) is
  'Enregistrements B2 d''un lot selon l''Annexe 29 (taxi) : 000, 1, [2, 2E, 4A, 4T, n×4U, 0..n×4, 5], 6, 999. Positions et constantes viennent des tables, jamais du code.';

revoke all on function public.b2_flow(uuid) from public, anon;
grant execute on function public.b2_flow(uuid) to authenticated, service_role;
