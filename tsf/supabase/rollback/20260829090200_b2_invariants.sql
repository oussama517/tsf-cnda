-- Rollback de 20260829090200_b2_invariants.
-- ATTENTION : lève l'immuabilité des factures validées et cesse de dériver les
-- totaux. Les données restent intactes, mais plus rien n'empêche de réécrire
-- une facture déjà transmise. À n'appliquer que pour revenir à un état
-- antérieur maîtrisé.

drop trigger if exists invoice_transports_guard_frozen on public.invoice_transports;
drop trigger if exists invoice_lines_guard_frozen      on public.invoice_lines;
drop trigger if exists invoices_guard_validated        on public.invoices;
drop trigger if exists invoices_sync_transport_status  on public.invoices;
drop trigger if exists invoice_transports_set_status   on public.invoice_transports;
drop trigger if exists invoice_transports_recompute    on public.invoice_transports;
drop trigger if exists invoice_lines_recompute         on public.invoice_lines;

drop function if exists app.guard_frozen_invoice_children();
drop function if exists app.guard_validated_invoice();
drop function if exists app.sync_invoice_transport_status();
drop function if exists app.set_invoice_transport_status();
drop function if exists app.touch_invoice_totals();
drop function if exists app.recompute_invoice_totals(uuid);
