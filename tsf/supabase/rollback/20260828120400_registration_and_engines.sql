-- Rollback de 20260828120400_registration_and_engines.
-- Ne retire que des fonctions et une vue : aucune donnée n'est perdue.

drop view if exists public.prescriptions_with_state;

drop function if exists public.register_noemie_return(text, public.noemie_status, uuid, uuid, text);
drop function if exists public.set_transmission_batch_status(uuid, public.batch_status);
drop function if exists public.create_transmission_batch(uuid[]);
drop function if exists public.transition_invoice(uuid, public.invoice_status);
drop function if exists public.next_invoice_number(public.invoice_kind);
drop function if exists public.dashboard_summary();
drop function if exists public.prescription_state(date, boolean);
drop function if exists public.prescription_state(date, boolean, date);
drop function if exists public.complete_registration(text, text, text, text, text, text, text, text, text, public.activity_type[]);
drop function if exists public.email_for_username(text);
