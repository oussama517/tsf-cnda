-- Rollback de 20260828120100_core_schema.
-- DESTRUCTIF : supprime les sociétés et les profils.
-- Les utilisateurs auth.users ne sont pas touchés : ils appartiennent à GoTrue.

drop function if exists app.is_admin();
drop function if exists app.current_user_role();
drop function if exists app.current_company_id();

drop table if exists public.company_activities;
drop table if exists public.profiles;
drop table if exists public.companies;
