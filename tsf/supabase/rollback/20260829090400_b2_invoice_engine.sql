-- Rollback de 20260829090400_b2_invoice_engine.
-- Retire les RPC de facturation B2. Aucune donnée n'est détruite : les
-- instantanés et les documents déjà enregistrés restent en place, simplement
-- plus rien ne sait en produire de nouveaux.

drop function if exists public.register_invoice_document(uuid, public.invoice_document_kind, smallint, text, smallint, bigint);
drop function if exists public.validate_invoice(uuid, text, date);
drop function if exists public.b2_invoice_payload(uuid);
drop function if exists public.b2_invoice_readiness(uuid);
drop function if exists public.effective_tariff(public.invoice_line_code, date);
drop function if exists public.set_invoice_transports(uuid, uuid[]);
drop function if exists app.invoice_transport_ids(uuid);
