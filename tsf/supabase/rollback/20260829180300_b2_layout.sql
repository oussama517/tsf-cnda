-- Rollback de 20260829180300_b2_layout.
-- ATTENTION : DÉTRUIT le plan des enregistrements B2, y compris les positions
-- confirmées et la trace de celles qui restaient à confirmer.
-- À appliquer après le rollback de 20260829180400.

drop function if exists app.b2_set(text, text, text, text);
drop function if exists app.b2_blank(text);
drop function if exists public.b2_layout_overlaps();
drop function if exists public.b2_layout_gaps();
drop table if exists public.b2_field_layout cascade;
