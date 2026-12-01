-- =============================================================================
-- Rollback de 20260903145000_return_file_kind_delivery_notices
--
-- RIEN À DÉFAIRE. PostgreSQL ne sait pas retirer une valeur d'un type énuméré
-- sans le recréer ; comme dans le retour arrière de
-- 20260903150000_delivery_notices, les deux valeurs sont conservées. Une valeur
-- inutilisée ne gêne personne.
-- =============================================================================
select 1;
