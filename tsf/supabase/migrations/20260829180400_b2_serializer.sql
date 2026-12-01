-- =============================================================================
-- 20260829180400_b2_serializer
-- Génération du fichier de facturation B2 TA d'un lot.
-- Rollback : supabase/rollback/20260829180400_b2_serializer.sql
--
-- Source : cahier des charges consolidé § 6, annexes A et B ; volet technique
-- CNDA § 1.2.4.
--
-- Le générateur n'écrit AUCUNE position en dur : il interroge
-- `public.b2_field_layout`. Les seize positions encore déduites y sont marquées
-- non confirmées et listées par `public.b2_layout_gaps()`. Corriger l'une
-- d'elles est un UPDATE, pas une modification de code.
-- =============================================================================

create table if not exists public.transmission_files (
  id            uuid primary key default gen_random_uuid(),
  batch_id      uuid        not null,
  company_id    uuid        not null references public.companies (id) on delete cascade,
  filename      text        not null,
  content       text        not null,
  sha256        text        not null check (sha256 ~ '^[0-9a-f]{64}$'),
  record_count  integer     not null check (record_count > 0),
  total_cents   bigint      not null check (total_cents >= 0),
  is_test       boolean     not null default true,
  created_at    timestamptz not null default now(),
  unique (batch_id),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete cascade
);

comment on table public.transmission_files is
  'Fichier B2 produit pour un lot. Immuable : le lot envoyé référence ce contenu, jamais une régénération.';

create or replace function app.forbid_transmission_file_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a generated B2 file is immutable'
    using errcode = '23514', hint = 'b2_file_immutable';
end
$$;

drop trigger if exists transmission_files_immutable on public.transmission_files;
create trigger transmission_files_immutable
  before update on public.transmission_files
  for each row execute function app.forbid_transmission_file_mutation();

alter table public.transmission_files enable row level security;
revoke all on public.transmission_files from public, anon, authenticated;
grant select on public.transmission_files to authenticated;
grant all on public.transmission_files to service_role;

drop policy if exists transmission_files_select_own on public.transmission_files;
create policy transmission_files_select_own on public.transmission_files
  for select to authenticated
  using (company_id = app.current_company_id());

-- ---------------------------------------------------------------------------
-- Sérialisation d'un lot.
--
-- Renvoie une ligne par enregistrement, ce qui permet de l'inspecter et de le
-- tester enregistrement par enregistrement plutôt que comme un bloc opaque.
-- ---------------------------------------------------------------------------
create or replace function public.b2_flow(p_batch_id uuid)
returns table (line_number integer, record_type text, content text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  c_software constant text := 'TSF 1.0.0';
  v_batch    public.transmission_batches;
  v_company  public.companies;
  v_invoice  public.invoices;
  v_patient  public.patients;
  v_insured  public.insureds;
  v_pres     public.prescriptions;
  v_presc    public.prescribers;
  v_rec      text;
  v_n        integer := 0;
  v_ids      uuid[];
  v_seq      integer;
  v_trips    integer;
  v_line     public.invoice_lines;
  v_tracer   record;
  v_job      record;
  v_total    bigint := 0;
  v_amo      bigint := 0;
  v_assure   bigint := 0;
  v_rate     integer;
  v_tz       text;
  v_act      text;
begin
  select * into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;
  select * into v_company from public.companies c where c.id = v_batch.company_id;
  v_tz := coalesce(v_company.timezone, 'Europe/Paris');

  -- --- Type 000 : en-tête de fichier --------------------------------------
  v_rec := app.b2_blank('000');
  v_rec := app.b2_set(v_rec, '000', 'numero_emetteur', v_company.am_number);
  v_rec := app.b2_set(v_rec, '000', 'numero_destinataire',
                      coalesce(v_company.b2_settings ->> 'destinataire', ''));
  v_rec := app.b2_set(v_rec, '000', 'date_creation',
                      to_char(v_batch.prepared_at at time zone v_tz, 'YYMMDD'));
  -- Seul le rang du lot est numérique : « LOT-2026-046 » livrerait
  -- « 2026046 », dont la troncature garderait « 202 ».
  v_rec := app.b2_set(v_rec, '000', 'numero_lot',
                      coalesce(substring(v_batch.number from '[0-9]+$'), '0'));
  -- Le volet technique impose d'y porter le nom du logiciel et sa version
  -- complète, pour identifier les flux pendant les tests à distance.
  v_rec := app.b2_set(v_rec, '000', 'zone_message', c_software);
  v_n := v_n + 1;
  return query select v_n, '000'::text, v_rec;

  -- --- Type 6 : certificat logiciel ---------------------------------------
  -- Son absence ou son erreur fait considérer la facture comme issue d'un
  -- logiciel non certifié : le champ n'est jamais laissé au hasard.
  v_rec := app.b2_blank('6');
  v_rec := app.b2_set(v_rec, '6', 'numero_agrement', v_company.b2_agreement_number);
  v_n := v_n + 1;
  return query select v_n, '6'::text, v_rec;

  for v_invoice in
    select i.* from public.invoices i
    join public.transmission_batch_invoices l on l.invoice_id = i.id
    where l.batch_id = p_batch_id
    order by i.number
  loop
    v_ids := app.invoice_transport_ids(v_invoice.id);
    v_trips := cardinality(v_ids);

    select p.* into v_patient
    from public.patients p
    join public.transport_jobs j on j.patient_id = p.id
    where j.id = v_ids[1];

    if v_patient.insured_id is not null then
      select * into v_insured from public.insureds s where s.id = v_patient.insured_id;
    end if;

    select * into v_pres
    from public.prescriptions pr
    where pr.transport_job_id = any (v_ids)
    order by pr.issued_on desc limit 1;

    if v_pres.prescriber_id is not null then
      select * into v_presc from public.prescribers pb where pb.id = v_pres.prescriber_id;
    end if;

    v_rate := coalesce(v_pres.coverage_rate, v_invoice.coverage_rate, 100);

    -- --- Type 2 : facture --------------------------------------------------
    v_rec := app.b2_blank('2');
    v_rec := app.b2_set(v_rec, '2', 'numero_facture', v_invoice.number);
    v_rec := app.b2_set(v_rec, '2', 'date_facturation', to_char(v_invoice.issued_on, 'YYMMDD'));
    -- Le NIR imprimé est celui de l'assuré dès qu'il diffère du bénéficiaire.
    v_rec := app.b2_set(v_rec, '2', 'nir_beneficiaire',
                        substring(coalesce(v_insured.nir, v_patient.nir, '') from 1 for 13));
    v_rec := app.b2_set(v_rec, '2', 'cle_nir',
                        substring(coalesce(v_insured.nir, v_patient.nir, '') from 14 for 2));
    v_rec := app.b2_set(v_rec, '2', 'rang_naissance', coalesce(v_patient.birth_rank, 1)::text);
    v_rec := app.b2_set(v_rec, '2', 'code_regime',  coalesce(v_company.b2_settings ->> 'regime', ''));
    v_rec := app.b2_set(v_rec, '2', 'code_caisse',  coalesce(v_company.b2_settings ->> 'caisse', ''));
    v_rec := app.b2_set(v_rec, '2', 'code_centre',  coalesce(v_company.b2_settings ->> 'centre', ''));
    v_rec := app.b2_set(v_rec, '2', 'date_naissance',
                        case when v_patient.birth_date is null then ''
                             else to_char(v_patient.birth_date, 'YYMMDD') end);
    v_rec := app.b2_set(v_rec, '2', 'nature_assurance', coalesce(v_pres.exemption_code, ''));
    v_n := v_n + 1;
    return query select v_n, '2'::text, v_rec;

    -- --- Type 2A : prescription et tiers payant ----------------------------
    v_rec := app.b2_blank('2A');
    v_rec := app.b2_set(v_rec, '2A', 'prescripteur_am', coalesce(v_presc.am_number, ''));
    v_rec := app.b2_set(v_rec, '2A', 'date_prescription',
                        case when v_pres.issued_on is null then ''
                             else to_char(v_pres.issued_on, 'YYMMDD') end);
    -- Destinataire du règlement : 15 en dispense totale, 05 en partielle,
    -- 00 en paiement direct. Le CDC lie ce code à la case cochée sur le papier.
    v_rec := app.b2_set(v_rec, '2A', 'destinataire_reglement',
                        case v_invoice.advance_waiver
                          when 'totale'    then '15'
                          when 'partielle' then '05'
                          else '00' end);
    v_n := v_n + 1;
    return query select v_n, '2A'::text, v_rec;

    -- --- Type 2E : RPPS et structure ---------------------------------------
    v_rec := app.b2_blank('2E');
    v_rec := app.b2_set(v_rec, '2E', 'rpps_prescripteur', coalesce(v_presc.rpps, ''));
    v_rec := app.b2_set(v_rec, '2E', 'identifiant_structure', coalesce(v_presc.structure_identifier, ''));
    v_n := v_n + 1;
    return query select v_n, '2E'::text, v_rec;

    -- --- Type 4A : forfait, un seul par facture ----------------------------
    select * into v_line from public.invoice_lines l
    where l.invoice_id = v_invoice.id and l.code = 'fx';

    v_act := upper(coalesce(v_invoice.forfait_kind::text, 'fx1'));
    v_rec := app.b2_blank('4A');
    v_rec := app.b2_set(v_rec, '4A', 'code_acte', v_act);
    v_rec := app.b2_set(v_rec, '4A', 'numero_executant', v_company.am_number);
    v_rec := app.b2_set(v_rec, '4A', 'date_acte',
                        to_char((select min(j.departure_at at time zone v_tz)::date
                                 from public.transport_jobs j where j.id = any (v_ids)), 'YYMMDD'));
    v_rec := app.b2_set(v_rec, '4A', 'quantite', '1');
    v_rec := app.b2_set(v_rec, '4A', 'coefficient', '100');
    v_rec := app.b2_set(v_rec, '4A', 'denombrement', v_trips::text);
    v_rec := app.b2_set(v_rec, '4A', 'prix_unitaire', coalesce(v_line.base_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'base_remboursement', coalesce(v_line.base_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'taux_remboursement', v_rate::text);
    v_rec := app.b2_set(v_rec, '4A', 'montant_amo', coalesce(v_line.organisme_cents, 0)::text);
    v_rec := app.b2_set(v_rec, '4A', 'depense', coalesce(v_line.base_cents, 0)::text);
    v_n := v_n + 1;
    return query select v_n, '4A'::text, v_rec;

    -- --- Type 4T : valorisation par défaut ---------------------------------
    -- L'Annexe « Facturation taxi » 07/2021 en fixe le contenu ; elle n'est pas
    -- fournie. L'enregistrement est émis à sa place dans l'ordre, vide.
    v_rec := app.b2_blank('4T');
    v_rec := app.b2_set(v_rec, '4T', 'numero_executant', v_company.am_number);
    v_n := v_n + 1;
    return query select v_n, '4T'::text, v_rec;

    -- --- Type 4U : un par trajet, dans l'ordre chronologique ---------------
    v_seq := 0;
    for v_job in
      select j.*, d.last_name as driver_name, ve.registration
      from public.transport_jobs j
      left join public.drivers d on d.id = j.driver_id
      left join public.vehicles ve on ve.id = j.vehicle_id
      where j.id = any (v_ids)
      order by coalesce(j.departure_at, j.scheduled_at)
    loop
      v_seq := v_seq + 1;
      v_rec := app.b2_blank('4U');
      v_rec := app.b2_set(v_rec, '4U', 'sequence', v_seq::text);
      v_rec := app.b2_set(v_rec, '4U', 'date_depart',
                          to_char(coalesce(v_job.departure_at, v_job.scheduled_at) at time zone v_tz, 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4U', 'heure_depart',
                          to_char(coalesce(v_job.departure_at, v_job.scheduled_at) at time zone v_tz, 'HH24MI'));
      v_rec := app.b2_set(v_rec, '4U', 'lieu_depart', coalesce(v_job.origin_insee, ''));
      v_rec := app.b2_set(v_rec, '4U', 'immatriculation', coalesce(v_job.registration, ''));
      -- Le CDC impose les huit premiers caractères, en correspondance avec le
      -- nom porté sur le papier.
      v_rec := app.b2_set(v_rec, '4U', 'nom_conducteur',
                          upper(substring(coalesce(v_job.driver_name, '') from 1 for 8)));
      v_rec := app.b2_set(v_rec, '4U', 'heure_arrivee',
                          case when v_job.arrival_at is null then ''
                               else to_char(v_job.arrival_at at time zone v_tz, 'HH24MI') end);
      v_rec := app.b2_set(v_rec, '4U', 'lieu_arrivee', coalesce(v_job.destination_insee, ''));
      v_rec := app.b2_set(v_rec, '4U', 'nombre_malades', v_job.passenger_count::text);
      -- Son absence entraîne un rejet systématique côté Assurance Maladie.
      v_rec := app.b2_set(v_rec, '4U', 'distance_reelle',
                          round(coalesce(v_job.distance_km, 0))::text);
      v_n := v_n + 1;
      return query select v_n, '4U'::text, v_rec;
    end loop;

    -- --- Type 4 : actes tarifants puis traceurs ----------------------------
    for v_line in
      select * from public.invoice_lines l
      where l.invoice_id = v_invoice.id and l.code <> 'fx'
      order by case l.code when 'kxn' then 1 when 'sx1' then 2
                           when 'pea' then 3 else 4 end
    loop
      v_rec := app.b2_blank('4');
      v_rec := app.b2_set(v_rec, '4', 'code_acte', upper(v_line.code::text));
      v_rec := app.b2_set(v_rec, '4', 'numero_executant', v_company.am_number);
      v_rec := app.b2_set(v_rec, '4', 'date_acte',
                          to_char((select min(j.departure_at at time zone v_tz)::date
                                   from public.transport_jobs j where j.id = any (v_ids)), 'YYMMDD'));
      -- La quantité de TMR est le nombre de trajets TPMR ; toutes les autres
      -- valent 01.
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
      v_n := v_n + 1;
      return query select v_n, '4'::text, v_rec;
    end loop;

    for v_tracer in select * from public.b2_tracer_acts(v_invoice.id) order by rank
    loop
      v_rec := app.b2_blank('4');
      v_rec := app.b2_set(v_rec, '4', 'code_acte', v_tracer.code);
      v_rec := app.b2_set(v_rec, '4', 'numero_executant', v_company.am_number);
      v_rec := app.b2_set(v_rec, '4', 'date_acte',
                          to_char((select min(j.departure_at at time zone v_tz)::date
                                   from public.transport_jobs j where j.id = any (v_ids)), 'YYMMDD'));
      v_rec := app.b2_set(v_rec, '4', 'quantite', v_tracer.quantity::text);
      v_rec := app.b2_set(v_rec, '4', 'coefficient', '100');
      v_rec := app.b2_set(v_rec, '4', 'denombrement', v_trips::text);
      v_rec := app.b2_set(v_rec, '4', 'prix_unitaire', '2');
      v_rec := app.b2_set(v_rec, '4', 'base_remboursement', v_tracer.base_cents::text);
      v_rec := app.b2_set(v_rec, '4', 'taux_remboursement', '0');
      v_rec := app.b2_set(v_rec, '4', 'montant_amo', '0');
      v_rec := app.b2_set(v_rec, '4', 'depense', '0');
      v_rec := app.b2_set(v_rec, '4', 'qualificatif_depense', 'G');
      v_n := v_n + 1;
      return query select v_n, '4'::text, v_rec;
    end loop;

    -- --- Type 5 : totaux de la facture -------------------------------------
    select coalesce(sum(l.base_cents), 0), coalesce(sum(l.organisme_cents), 0),
           coalesce(sum(l.insured_cents), 0)
      into v_total, v_amo, v_assure
    from public.invoice_lines l where l.invoice_id = v_invoice.id;

    v_rec := app.b2_blank('5');
    v_rec := app.b2_set(v_rec, '5', 'total_facture', v_total::text);
    v_rec := app.b2_set(v_rec, '5', 'total_amo', v_amo::text);
    v_rec := app.b2_set(v_rec, '5', 'participation_assure', v_assure::text);
    v_rec := app.b2_set(v_rec, '5', 'total_amc', '0');
    v_n := v_n + 1;
    return query select v_n, '5'::text, v_rec;
  end loop;

  -- --- Type 999 : fin de fichier ------------------------------------------
  select coalesce(sum(l.base_cents), 0) into v_total
  from public.invoice_lines l
  join public.transmission_batch_invoices bi on bi.invoice_id = l.invoice_id
  where bi.batch_id = p_batch_id;

  v_rec := app.b2_blank('999');
  v_rec := app.b2_set(v_rec, '999', 'nombre_enregistrements', (v_n + 1)::text);
  v_rec := app.b2_set(v_rec, '999', 'total_fichier', v_total::text);
  v_n := v_n + 1;
  return query select v_n, '999'::text, v_rec;
end
$$;

comment on function public.b2_flow(uuid) is
  'Enregistrements B2 d''un lot, un par ligne. Les positions viennent de b2_field_layout, jamais du code.';

revoke all on function public.b2_flow(uuid) from public, anon;
grant execute on function public.b2_flow(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Production et conservation du fichier.
--
-- SECURITY DEFINER : `transmission_files` est en lecture seule pour
-- l'application, comme les instantanés et les documents. Un fichier B2 déclaré
-- sans être produit par le moteur ne prouverait rien.
--
-- Idempotente : un lot n'a qu'un fichier. Rejouer après un échec réseau renvoie
-- l'existant plutôt que d'en fabriquer un second, ce qui ferait diverger
-- l'empreinte de ce qui a été transmis.
-- ---------------------------------------------------------------------------
create or replace function public.build_b2_file(p_batch_id uuid)
returns public.transmission_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_batch   public.transmission_batches;
  v_comp    public.companies;
  v_row     public.transmission_files;
  v_content text;
  v_count   integer;
  v_total   bigint;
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

  select * into v_row from public.transmission_files f where f.batch_id = p_batch_id;
  if found then
    return v_row;
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  if coalesce(btrim(v_comp.am_number), '') = '' then
    raise exception 'the company has no AM number'
      using errcode = '22023', hint = 'missing_am_number';
  end if;
  -- Le numéro générique de test ne doit jamais partir en production, et le
  -- volet technique du CNDA l'écrit en toutes lettres.
  if not v_comp.b2_test_mode and v_comp.b2_agreement_number = 'TESTCNDA0100' then
    raise exception 'the generic CNDA test number cannot be used in production'
      using errcode = '23514', hint = 'test_number_in_production';
  end if;

  select string_agg(f.content, E'\n' order by f.line_number), count(*)
    into v_content, v_count
  from public.b2_flow(p_batch_id) f;

  if v_content is null then
    raise exception 'the batch produced no record'
      using errcode = '22023', hint = 'empty_flow';
  end if;

  select coalesce(sum(l.base_cents), 0) into v_total
  from public.invoice_lines l
  join public.transmission_batch_invoices bi on bi.invoice_id = l.invoice_id
  where bi.batch_id = p_batch_id;

  insert into public.transmission_files
    (batch_id, company_id, filename, content, sha256, record_count, total_cents, is_test)
  values (
    p_batch_id, v_company,
    btrim(v_comp.am_number) || '_' || v_batch.number || '.b2',
    v_content,
    encode(extensions.digest(v_content, 'sha256'), 'hex'),
    v_count, v_total, v_comp.b2_test_mode
  )
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.build_b2_file(uuid) is
  'Produit et conserve le fichier B2 d''un lot. Idempotente : un lot n''a qu''un fichier, dont l''empreinte est celle transmise.';

revoke all on function public.build_b2_file(uuid) from public, anon;
grant execute on function public.build_b2_file(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Un lot ne part pas sans son fichier.
--
-- Marquer « envoyé » un lot dont aucun fichier n'a été produit laisserait
-- croire à une transmission qui n'a jamais eu lieu, et l'absence de retour
-- NOEMIE resterait inexplicable.
-- ---------------------------------------------------------------------------
create or replace function public.set_transmission_batch_status(
  p_batch_id uuid,
  p_status   public.batch_status
)
returns public.transmission_batches
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch   public.transmission_batches;
  v_allowed public.batch_status[];
begin
  select * into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  if v_batch.status = p_status then
    return v_batch;
  end if;

  v_allowed := case v_batch.status
    when 'prepare' then array['envoye']
    when 'envoye'  then array['accepte', 'rejete']
    else array[]::text[]
  end::public.batch_status[];

  if not (p_status = any (v_allowed)) then
    raise exception 'invalid batch transition % -> %', v_batch.status, p_status
      using errcode = '23514', hint = 'invalid_batch_transition';
  end if;

  if p_status = 'envoye' then
    if v_batch.prepared_at < now() - interval '90 days' then
      raise exception 'a batch older than 90 days is refused by the CNDA frontal server'
        using errcode = '23514', hint = 'batch_too_old';
    end if;
    if not exists (select 1 from public.transmission_files f where f.batch_id = p_batch_id) then
      raise exception 'no B2 file has been produced for this batch'
        using errcode = '23514', hint = 'b2_file_missing';
    end if;
  end if;

  update public.transmission_batches b
     set status  = p_status,
         sent_at = coalesce(b.sent_at, case when p_status = 'envoye' then now() end)
   where b.id = p_batch_id
  returning * into v_batch;

  return v_batch;
end
$$;

revoke all on function public.set_transmission_batch_status(uuid, public.batch_status) from public, anon;
grant execute on function public.set_transmission_batch_status(uuid, public.batch_status) to authenticated, service_role;
