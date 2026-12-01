-- Rollback de 20260829200200_b2_serializer_v2.
-- ATTENTION : le générateur revient à une structure SANS en-tête de lot et
-- dont le pied de lot ne comptabilise rien. Les lots produits ensuite ne
-- seraient pas identifiables par le destinataire.
--
-- À appliquer AVANT le rollback de 20260829200000 : le générateur d'origine
-- référence les clés du plan déduit.

drop function if exists app.b2_stamp(text, text, text, text, text);
drop function if exists app.b2_record(text);
drop table if exists public.b2_field_constants cascade;

\echo 'Rejouer supabase/migrations/20260829180400_b2_serializer.sql pour'
\echo 'restaurer public.b2_flow et public.b2_layout_gaps dans leur forme'
\echo 'antérieure. Le flux produit sera alors celui de la structure fausse.'
