-- Rollback de 20260828120300_rls_policies.
-- ATTENTION : désactive la RLS. À n'exécuter que pour revenir à un état
-- antérieur maîtrisé, jamais pour « débloquer » un développement.

drop trigger if exists profiles_guard_privileges on public.profiles;
drop function if exists app.guard_profile_privileges();

drop policy if exists companies_select_own            on public.companies;
drop policy if exists companies_update_admin          on public.companies;
drop policy if exists profiles_select_same_company    on public.profiles;
drop policy if exists profiles_update_self_or_admin   on public.profiles;
drop policy if exists profiles_delete_admin           on public.profiles;
drop policy if exists company_activities_select_own   on public.company_activities;
drop policy if exists company_activities_insert_admin on public.company_activities;
drop policy if exists company_activities_delete_admin on public.company_activities;

do $$
declare
  target text;
  suffix text;
begin
  foreach target in array array[
    'patients', 'shared_transport_groups', 'transport_jobs', 'prescriptions',
    'invoices', 'transmission_batches', 'transmission_batch_invoices', 'noemie_returns'
  ]
  loop
    foreach suffix in array array['_select_own', '_insert_own', '_update_own', '_delete_own']
    loop
      execute format('drop policy if exists %I on public.%I', target || suffix, target);
    end loop;
  end loop;

  foreach target in array array[
    'companies', 'profiles', 'company_activities',
    'patients', 'shared_transport_groups', 'transport_jobs', 'prescriptions',
    'invoices', 'transmission_batches', 'transmission_batch_invoices', 'noemie_returns'
  ]
  loop
    execute format('alter table public.%I disable row level security', target);
  end loop;
end
$$;
