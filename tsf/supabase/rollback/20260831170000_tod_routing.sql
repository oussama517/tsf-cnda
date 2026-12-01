-- =============================================================================
-- Rollback de 20260831170000_tod_routing.
-- L'acheminement redevient aveugle à la TOD, et le centre informatique cesse
-- d'être garanti à 000 en environnement de test.
-- =============================================================================

drop function if exists public.tod_routing_readiness();

create or replace function app.invoice_routing(p_invoice_id uuid)
returns table (
  health_fund_id uuid,
  fund_name      text,
  grand_regime   text,
  caisse         text,
  centre         text,
  supports_teletransmission boolean,
  contract_type  text,
  oc_number      text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ids     uuid[] := app.invoice_transport_ids(p_invoice_id);
  v_fund    public.health_funds;
  v_mutual  public.mutuals;
  v_patient public.patients;
  v_company public.companies;
  v_fund_id uuid;
  v_mut_id  uuid;
  v_pat_id  uuid;
begin
  if cardinality(v_ids) = 0 then
    return;
  end if;

  -- La prescription retenue est la plus récente rattachée à l'un des trajets,
  -- comme partout ailleurs dans la chaîne. Diverger ici ferait acheminer la
  -- facture vers une caisse que la tarification n'a pas utilisée.
  select pr.health_fund_id, pr.mutual_id, j.patient_id
    into v_fund_id, v_mut_id, v_pat_id
  from public.prescriptions pr
  join public.transport_jobs j on j.id = pr.transport_job_id
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;

  if v_pat_id is null then
    select j.patient_id into v_pat_id
    from public.transport_jobs j where j.id = v_ids[1];
  end if;

  select * into v_patient from public.patients p where p.id = v_pat_id;
  select * into v_company from public.companies c
  where c.id = (select i.company_id from public.invoices i where i.id = p_invoice_id);

  if v_fund_id is not null then
    select * into v_fund from public.health_funds f where f.id = v_fund_id;
  end if;
  if v_mut_id is not null then
    select * into v_mutual from public.mutuals m where m.id = v_mut_id;
  end if;

  return query select
    v_fund.id,
    coalesce(v_fund.name, ''),
    coalesce(nullif(v_fund.grand_regime, ''), nullif(v_patient.am_grand_regime, ''),
             coalesce(v_company.b2_settings ->> 'regime', '')),
    coalesce(nullif(v_fund.caisse, ''), nullif(v_patient.am_caisse, ''),
             coalesce(v_company.b2_settings ->> 'caisse', '')),
    coalesce(nullif(v_fund.centre, ''), nullif(v_patient.am_centre, ''),
             coalesce(v_company.b2_settings ->> 'centre', '')),
    coalesce(v_fund.supports_teletransmission, true),
    coalesce(v_mutual.contract_type, ''),
    coalesce(v_mutual.oc_number, '');
end
$$;

revoke all on function app.invoice_routing(uuid) from public, anon;
grant execute on function app.invoice_routing(uuid) to authenticated, service_role;

alter table public.companies drop constraint if exists companies_test_centre_informatique;
drop table if exists public.tod_entries;
