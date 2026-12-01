\echo '-- 01 : le seed est idempotent'

create temp table _counts_before as
select (select count(*) from public.companies)      as companies,
       (select count(*) from public.profiles)       as profiles,
       (select count(*) from public.transport_jobs) as jobs,
       (select count(*) from public.invoices)       as invoices,
       (select count(*) from public.prescriptions)  as prescriptions;

-- Rejoué tel quel, exactement comme le ferait un `supabase db reset` interrompu
-- puis relancé, ou un seedIfNeeded() côté iOS.
\ir ../seed.sql

do $$
declare
  b record;
begin
  select * into b from _counts_before;

  assert (select count(*) from public.companies)      = b.companies,
    'Le seed rejoué a modifié le nombre de sociétés.';
  assert (select count(*) from public.profiles)       = b.profiles,
    'Le seed rejoué a modifié le nombre de profils.';
  assert (select count(*) from public.transport_jobs) = b.jobs,
    'Le seed rejoué a modifié le nombre de transports.';
  assert (select count(*) from public.invoices)       = b.invoices,
    'Le seed rejoué a modifié le nombre de factures.';
  assert (select count(*) from public.prescriptions)  = b.prescriptions,
    'Le seed rejoué a modifié le nombre de prescriptions.';

  -- Un seul compte demo, quel que soit le nombre d'exécutions.
  assert (select count(*) from auth.users where email = 'demo@tsf.fr') = 1,
    'Le compte de démonstration a été dupliqué.';
end
$$;

drop table _counts_before;
\echo '   ok'
