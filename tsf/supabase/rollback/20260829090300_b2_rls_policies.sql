-- Rollback de 20260829090300_b2_rls_policies.
-- ATTENTION : désactive la RLS sur des tables portant des NIR, des données de
-- droits et des instantanés complets. À n'exécuter que pour revenir à un état
-- antérieur maîtrisé, jamais pour « débloquer » un développement.

do $$
declare
  target text;
  suffix text;
begin
  foreach target in array array[
    'insureds', 'prescribers', 'drivers', 'vehicles',
    'invoice_transports', 'invoice_lines'
  ]
  loop
    foreach suffix in array array['_select_own', '_insert_own', '_update_own', '_delete_own']
    loop
      execute format('drop policy if exists %I on public.%I', target || suffix, target);
    end loop;
  end loop;
end
$$;

drop policy if exists company_tariffs_select_own        on public.company_tariffs;
drop policy if exists company_tariffs_insert_admin      on public.company_tariffs;
drop policy if exists company_tariffs_update_admin      on public.company_tariffs;
drop policy if exists company_tariffs_delete_admin      on public.company_tariffs;
drop policy if exists b2_invoice_snapshots_select_own   on public.b2_invoice_snapshots;
drop policy if exists invoice_documents_select_own      on public.invoice_documents;

do $$
declare
  target text;
begin
  foreach target in array array[
    'insureds', 'prescribers', 'drivers', 'vehicles', 'company_tariffs',
    'invoice_transports', 'invoice_lines', 'b2_invoice_snapshots', 'invoice_documents'
  ]
  loop
    execute format('alter table public.%I disable row level security', target);
  end loop;
end
$$;
