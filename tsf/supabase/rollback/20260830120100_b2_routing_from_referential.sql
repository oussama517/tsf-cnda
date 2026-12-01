-- Rollback de 20260830120100_b2_routing_from_referential.
--
-- Rend au générateur son acheminement d'origine : régime, caisse et centre lus
-- sur le bénéficiaire, et zones de l'organisme complémentaire laissées à blanc.
--
-- À appliquer AVANT le rollback de 20260830120000.
--
-- Rejouer supabase/migrations/20260829200200_b2_serializer_v2.sql suffit à
-- restaurer la fonction : elle s'y termine par un `create or replace`.

\echo 'Rejouer supabase/migrations/20260829200200_b2_serializer_v2.sql pour'
\echo 'restaurer public.b2_flow sans le référentiel de caisses.'
