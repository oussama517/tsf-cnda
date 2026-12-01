-- Rollback de 20260828120000_extensions_and_enums.
-- À n'exécuter qu'après les rollbacks des migrations postérieures.
-- L'extension pgcrypto n'est pas supprimée : elle est partagée par la plateforme.

drop function if exists app.touch_updated_at();

drop type if exists public.noemie_status;
drop type if exists public.batch_status;
drop type if exists public.invoice_kind;
drop type if exists public.invoice_status;
drop type if exists public.prescription_state;
drop type if exists public.transport_status;
drop type if exists public.patient_record_status;
drop type if exists public.user_role;
drop type if exists public.activity_type;

drop schema if exists app;
