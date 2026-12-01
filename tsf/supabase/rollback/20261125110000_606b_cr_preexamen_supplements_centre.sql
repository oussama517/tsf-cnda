-- Rollback : ré-appliquer public.b2_invoice_payload de 20260918160000, puis
drop function if exists app.invoice_local_supplement_detail(uuid[]);
drop function if exists app.trip_local_supplement_cents(uuid);
update public.patients set payment_center = 'CNDA TESTS' where payment_center = 'CPAM 348 - Centre de paiement 9881';
