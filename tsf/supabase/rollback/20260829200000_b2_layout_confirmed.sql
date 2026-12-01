-- Rollback de 20260829200000_b2_layout_confirmed.
-- ATTENTION : REMET EN PLACE LES NEUF POSITIONS FAUSSES corrigées par la
-- migration. Un fichier B2 produit après ce rollback serait rejeté par le
-- serveur Frontal, sans message exploitable.
--
-- Il n'existe pas de rollback honnête d'une correction de conformité : le seul
-- retour en arrière possible est de rejouer 20260829180300, dont le plan
-- portait seize positions déduites. Ce fichier le fait explicitement, plutôt
-- que de laisser croire à une opération neutre.
--
-- À appliquer après le rollback de 20260829200200.

drop function if exists app.b2_identifier_key(text);

delete from public.b2_field_layout;
\echo 'Plan B2 vidé. Rejouer supabase/migrations/20260829180300_b2_layout.sql'
\echo 'pour retrouver le plan déduit — SEIZE positions non confirmées, dont'
\echo 'NEUF connues comme fausses.'
