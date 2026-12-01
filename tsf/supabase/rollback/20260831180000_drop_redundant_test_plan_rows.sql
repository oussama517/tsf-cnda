-- =============================================================================
-- Rollback de 20260831180000_drop_redundant_test_plan_rows.
--
-- La vue conserve `ps_number` : le retirer supposerait de la recréer, et une
-- colonne en trop ne gêne aucun appelant.
-- =============================================================================

create or replace function public.test_plan_rows()
returns table (
  invoice_number   text,
  batch_number     text,
  ps_number        text,
  b2_file_id       text,
  sent_at          timestamptz,
  batch_status     public.batch_status,
  return_reference text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select i.number, b.number, c.am_number,
         btrim(substring(split_part(f.content, E'\n', 1) from 50 for 6)),
         b.sent_at, b.status,
         coalesce((select r.reference from public.return_files r
                    where r.batch_id = b.id and r.reference <> ''
                    order by r.received_at desc limit 1), '')
  from public.transmission_batch_invoices bi
  join public.transmission_batches b on b.id = bi.batch_id
  join public.invoices i             on i.id = bi.invoice_id
  join public.companies c            on c.id = b.company_id
  left join public.transmission_files f on f.batch_id = b.id
  where b.company_id = app.current_company_id()
  order by b.sent_at nulls last, b.number, i.number;
$$;

revoke all on function public.test_plan_rows() from public, anon;
grant execute on function public.test_plan_rows() to authenticated, service_role;
