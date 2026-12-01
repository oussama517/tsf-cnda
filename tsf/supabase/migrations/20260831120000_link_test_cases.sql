-- =============================================================================
-- 20260831120000_link_test_cases
-- Rattacher une facture au cas du plan qu'elle joue.
-- Rollback : supabase/rollback/20260831120000_link_test_cases.sql
--
-- La table `cnda_test_executions` existait, mais rien ne l'écrivait : le
-- registre affichait donc vingt-huit lignes « à jouer », indéfiniment. Sans ce
-- rattachement, le classeur du CNDA se remplit à la main, et se remplit faux —
-- personne ne se souvient, trois semaines plus tard, quelle facture portait le
-- cas 15 Bis.
--
-- POURQUOI UNE FONCTION PLUTÔT QUE L'ÉCRITURE DIRECTE
--
-- Deux vérifications que la table ne peut pas faire seule : le code de cas doit
-- exister au plan publié — « 15bis » ou « NP1 » se saisissent vite et ne
-- correspondent à rien — et la facture doit être une facture de transport, la
-- seule espèce qui produise un flux B2.
-- =============================================================================

create or replace function public.link_cnda_test_case(
  p_case_code  text,
  p_invoice_id uuid,
  p_notes      text default ''
)
returns public.cnda_test_executions
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_code    text := btrim(coalesce(p_case_code, ''));
  v_invoice public.invoices;
  v_row     public.cnda_test_executions;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  if not exists (select 1 from public.cnda_test_cases() c where c.case_code = v_code) then
    raise exception 'unknown CNDA test case %', v_code
      using errcode = '22023', hint = 'unknown_test_case';
  end if;

  select * into v_invoice from public.invoices i
  where i.id = p_invoice_id and i.company_id = v_company;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;
  if v_invoice.kind <> 'transport' then
    raise exception 'only a transport invoice produces a B2 flow'
      using errcode = '23514', hint = 'invoice_not_transport';
  end if;

  -- Rejouer un cas REMPLACE son rattachement. Le classeur ne porte qu'un
  -- numéro de facture par ligne : en empiler deux le rendrait inexploitable.
  insert into public.cnda_test_executions (company_id, case_code, invoice_id, editor_notes)
  values (v_company, v_code, p_invoice_id, left(coalesce(p_notes, ''), 500))
  on conflict (company_id, case_code) do update
    set invoice_id   = excluded.invoice_id,
        editor_notes = excluded.editor_notes
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.link_cnda_test_case(text, uuid, text) is
  'Rattache une facture au cas du plan de tests qu''elle joue. Refuse un code de cas absent du plan publié, et une facture qui ne produirait pas de flux B2.';

revoke all on function public.link_cnda_test_case(text, uuid, text) from public, anon;
grant execute on function public.link_cnda_test_case(text, uuid, text) to authenticated, service_role;

create or replace function public.unlink_cnda_test_case(p_case_code text)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  delete from public.cnda_test_executions e
  where e.company_id = v_company and e.case_code = btrim(coalesce(p_case_code, ''));
  return found;
end
$$;

comment on function public.unlink_cnda_test_case(text) is
  'Détache une facture d''un cas. Le cas repasse « à jouer » ; la facture, le lot et le fichier ne sont pas touchés.';

revoke all on function public.unlink_cnda_test_case(text) from public, anon;
grant execute on function public.unlink_cnda_test_case(text) to authenticated, service_role;
