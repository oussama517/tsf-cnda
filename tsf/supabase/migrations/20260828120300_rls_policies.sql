-- =============================================================================
-- 20260828120300_rls_policies
-- Row Level Security : isolation multi-société et séparation des rôles.
-- Rollback : supabase/rollback/20260828120300_rls_policies.sql
--
-- Principe unique : la société de l'appelant ne vient QUE de son JWT, via
-- app.current_company_id(). Aucun `company_id` transmis par le client n'est
-- jamais pris pour argent comptant — il est comparé, jamais utilisé tel quel.
--
-- Comportement en cas d'absence de session : app.current_company_id() renvoie
-- NULL, `company_id = NULL` s'évalue à NULL, et une policy qui ne vaut pas TRUE
-- refuse. La sécurité est donc fermée par défaut, y compris pour un utilisateur
-- authentifié dont l'inscription n'a pas été menée à son terme.
--
-- Note : on n'active PAS `force row level security`. Les fonctions SECURITY
-- DEFINER s'exécutent avec le rôle propriétaire et doivent pouvoir lire
-- `profiles` sans policy, sous peine de récursion. Les tests doivent donc
-- toujours prendre explicitement le rôle `authenticated`.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Privilèges de base.
-- `anon` ne reçoit aucun droit sur les données métier : la RLS n'est pas la
-- seule barrière, le privilège SQL est retiré en amont.
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array[
    'companies', 'profiles', 'company_activities',
    'patients', 'shared_transport_groups', 'transport_jobs', 'prescriptions',
    'invoices', 'transmission_batches', 'transmission_batch_invoices', 'noemie_returns'
  ]
  loop
    execute format('alter table public.%I enable row level security', target);
    execute format('revoke all on public.%I from public, anon', target);
    execute format(
      'grant select, insert, update, delete on public.%I to authenticated', target
    );
    execute format('grant all on public.%I to service_role', target);
  end loop;
end
$$;

-- ---------------------------------------------------------------------------
-- companies
-- Création réservée à public.complete_registration() : aucune policy INSERT
-- n'est accordée à `authenticated`. Suppression jamais autorisée depuis l'app.
-- ---------------------------------------------------------------------------
drop policy if exists companies_select_own on public.companies;
create policy companies_select_own on public.companies
  for select to authenticated
  using (id = app.current_company_id());

drop policy if exists companies_update_admin on public.companies;
create policy companies_update_admin on public.companies
  for update to authenticated
  using (id = app.current_company_id() and app.is_admin())
  with check (id = app.current_company_id());

-- ---------------------------------------------------------------------------
-- profiles
-- ---------------------------------------------------------------------------
drop policy if exists profiles_select_same_company on public.profiles;
create policy profiles_select_same_company on public.profiles
  for select to authenticated
  using (company_id = app.current_company_id());

-- Chacun modifie sa fiche ; un admin modifie celles de sa société. Les colonnes
-- sensibles sont verrouillées par le trigger ci-dessous, car une policy ne peut
-- pas comparer l'ancienne et la nouvelle ligne dans une même expression.
drop policy if exists profiles_update_self_or_admin on public.profiles;
create policy profiles_update_self_or_admin on public.profiles
  for update to authenticated
  using (company_id = app.current_company_id() and (id = auth.uid() or app.is_admin()))
  with check (company_id = app.current_company_id());

drop policy if exists profiles_delete_admin on public.profiles;
create policy profiles_delete_admin on public.profiles
  for delete to authenticated
  using (company_id = app.current_company_id() and app.is_admin() and id <> auth.uid());

create or replace function app.guard_profile_privileges()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Le rattachement à une société est immuable. C'est la garantie qu'un
  -- utilisateur ne peut pas migrer vers une autre société, même administrateur.
  if new.company_id is distinct from old.company_id then
    raise exception 'company_id is immutable'
      using errcode = 'check_violation', hint = 'company_change_forbidden';
  end if;

  -- Seul un admin peut promouvoir ou rétrograder.
  if new.role is distinct from old.role and not app.is_admin() then
    raise exception 'only an admin can change roles'
      using errcode = 'insufficient_privilege', hint = 'role_change_forbidden';
  end if;

  return new;
end
$$;

drop trigger if exists profiles_guard_privileges on public.profiles;
create trigger profiles_guard_privileges
  before update on public.profiles
  for each row execute function app.guard_profile_privileges();

-- ---------------------------------------------------------------------------
-- company_activities — paramètre de structure, donc réservé aux administrateurs.
-- ---------------------------------------------------------------------------
drop policy if exists company_activities_select_own on public.company_activities;
create policy company_activities_select_own on public.company_activities
  for select to authenticated
  using (company_id = app.current_company_id());

drop policy if exists company_activities_insert_admin on public.company_activities;
create policy company_activities_insert_admin on public.company_activities
  for insert to authenticated
  with check (company_id = app.current_company_id() and app.is_admin());

drop policy if exists company_activities_delete_admin on public.company_activities;
create policy company_activities_delete_admin on public.company_activities
  for delete to authenticated
  using (company_id = app.current_company_id() and app.is_admin());

-- ---------------------------------------------------------------------------
-- Tables métier : tout membre de la société y accède, aucun accès en dehors.
-- Les quatre commandes sont couvertes explicitement pour chaque table, comme
-- l'exige la passation.
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array[
    'patients', 'shared_transport_groups', 'transport_jobs', 'prescriptions',
    'invoices', 'transmission_batches', 'transmission_batch_invoices', 'noemie_returns'
  ]
  loop
    execute format('drop policy if exists %I on public.%I', target || '_select_own', target);
    execute format($p$
      create policy %I on public.%I
        for select to authenticated
        using (company_id = app.current_company_id())
    $p$, target || '_select_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_insert_own', target);
    execute format($p$
      create policy %I on public.%I
        for insert to authenticated
        with check (company_id = app.current_company_id())
    $p$, target || '_insert_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_update_own', target);
    execute format($p$
      create policy %I on public.%I
        for update to authenticated
        using (company_id = app.current_company_id())
        with check (company_id = app.current_company_id())
    $p$, target || '_update_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_delete_own', target);
    execute format($p$
      create policy %I on public.%I
        for delete to authenticated
        using (company_id = app.current_company_id())
    $p$, target || '_delete_own', target);
  end loop;
end
$$;
