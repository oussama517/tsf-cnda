-- =============================================================================
-- Rollback de 20260830190000_traceability_and_test_plan.
-- Deux lectures retirées ; aucune donnée n'en dépend.
-- =============================================================================

drop function if exists public.test_plan_rows();
drop function if exists public.secured_billing_data();
drop function if exists public.tariff_referential_history(integer, date);
