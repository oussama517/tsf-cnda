-- Rollback de 20260829090100_b2_invoice_fields.
-- ATTENTION : DÉTRUIT DES DONNÉES. Supprime les instantanés, les documents, les
-- lignes de tarification, le rattachement facture -> trajets, et toutes les
-- colonnes 606b ajoutées aux tables existantes.
--
-- Les tables et colonnes d'origine ne sont PAS touchées : après ce rollback, le
-- schéma retrouve exactement son état du 2026-08-28.

drop table if exists public.invoice_documents    cascade;
drop table if exists public.b2_invoice_snapshots cascade;
drop table if exists public.invoice_lines        cascade;
drop table if exists public.invoice_transports   cascade;

drop function if exists app.forbid_snapshot_mutation();

drop trigger if exists patients_guard_nir on public.patients;

alter table public.invoices
  drop column if exists annex_sheet_count,
  drop column if exists has_annex,
  drop column if exists validated_at,
  drop column if exists insured_signature_path,
  drop column if exists signature_impossible,
  drop column if exists signed_on,
  drop column if exists signed_city,
  drop column if exists subrogation,
  drop column if exists shared_transport_refused,
  drop column if exists direct_payment,
  drop column if exists advance_waiver,
  drop column if exists coverage_rate,
  drop column if exists forfait_kind,
  drop column if exists trip_count;

alter table public.transport_jobs
  drop column if exists is_tpmr,
  drop column if exists toll_cents,
  drop column if exists toll_badge_number,
  drop column if exists local_supplement_cents,
  drop column if exists km_rate_cents,
  drop column if exists empty_leg_hospitalisation,
  drop column if exists vehicle_id,
  drop column if exists driver_id,
  drop column if exists distance_km,
  drop column if exists shared_discount_percent,
  drop column if exists is_solo_long_distance,
  drop column if exists passenger_count,
  drop column if exists surcharge_kind,
  drop column if exists destination_finess,
  drop column if exists origin_finess,
  drop column if exists destination_insee,
  drop column if exists origin_insee,
  drop column if exists direction,
  drop column if exists arrival_at,
  drop column if exists departure_at;

alter table public.prescriptions
  drop column if exists pec_payload,
  drop column if exists coverage_rate,
  drop column if exists exemption_code,
  drop column if exists mutual,
  drop column if exists fund,
  drop column if exists online_number,
  drop column if exists prescriber_id;

alter table public.patients
  drop column if exists third_party_accident_on,
  drop column if exists third_party_accident,
  drop column if exists insured_id,
  drop column if exists mutual_section,
  drop column if exists payment_center,
  drop column if exists birth_date,
  drop column if exists nir,
  drop column if exists birth_name;

alter table public.companies
  drop column if exists signature_storage_path,
  drop column if exists stamp_storage_path,
  drop column if exists signature_city,
  drop column if exists b2_settings,
  drop column if exists am_number;
