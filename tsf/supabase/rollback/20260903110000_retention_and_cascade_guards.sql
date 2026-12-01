-- =============================================================================
-- Rollback de 20260903110000_retention_and_cascade_guards.
--
-- Rend aux clés étrangères leur cascade, au fichier émis sa seule immuabilité
-- en modification, et retire la garde sur les retours.
--
-- Ce retour arrière REMET EN PLACE les deux chemins de destruction que la
-- migration fermait. Il n'existe que pour dénouer une migration, jamais pour
-- être laissé en place.
-- =============================================================================

do $$
declare
  v_table text;
  v_name  text;
begin
  foreach v_table in array array['transmission_files', 'transmissions']
  loop
    select con.conname into v_name
    from pg_constraint con
    join pg_class c on c.oid = con.conrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = v_table
      and con.contype = 'f'
      and con.confrelid = 'public.transmission_batches'::regclass;

    if v_name is not null then
      execute format('alter table public.%I drop constraint %I', v_table, v_name);
    end if;

    execute format(
      'alter table public.%I add constraint %I foreign key (batch_id, company_id) '
      || 'references public.transmission_batches (id, company_id) on delete cascade',
      v_table, v_table || '_batch_id_company_id_fkey');
  end loop;
end
$$;

create or replace function app.forbid_transmission_file_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a generated B2 file is immutable'
    using errcode = '23514', hint = 'b2_file_immutable';
end
$$;

drop trigger if exists transmission_files_immutable on public.transmission_files;
create trigger transmission_files_immutable
  before update on public.transmission_files
  for each row execute function app.forbid_transmission_file_mutation();

drop function if exists public.batch_retention_status(uuid);
drop view if exists public.noemie_payment_references_active;
drop table if exists public.noemie_payment_references;
