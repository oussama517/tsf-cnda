-- =============================================================================
-- 20260903145000_return_file_kind_delivery_notices
-- Les valeurs « avis_remise » et « avis_non_remise », validées avant que
-- 20260903150000_delivery_notices ne les emploie.
-- Rollback : supabase/rollback/20260903145000_return_file_kind_delivery_notices.sql
--
-- POURQUOI UNE MIGRATION À PART
--
-- `supabase db push` applique chaque fichier dans une transaction, et
-- PostgreSQL refuse d'employer une valeur d'énumération ajoutée dans la
-- transaction en cours (SQLSTATE 55P04, « unsafe use of new value »). La
-- fonction SQL de 20260903150000 qui cite « avis_non_remise » a donc échoué au
-- premier déploiement sur un projet Supabase réel, le 15/09/2026. Ajoutées et
-- validées ici, les deux valeurs existent quand 20260903150000 s'applique : ses
-- « add value if not exists » n'y font plus rien, le fichier reste inchangé.
-- =============================================================================

alter type public.return_file_kind add value if not exists 'avis_remise';
alter type public.return_file_kind add value if not exists 'avis_non_remise';
