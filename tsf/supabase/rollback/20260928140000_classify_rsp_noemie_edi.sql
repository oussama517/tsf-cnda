-- =============================================================================
-- Rollback de 20260928140000_classify_rsp_noemie_edi
-- Rétablit classify_return_file() dans sa version antérieure (référence lue au
-- seul nom de fichier, aucun décodage du corps EDI). À n'utiliser qu'en cas de
-- régression : sans le correctif, les RSP NOEMIE en corps BASE64 restent classés
-- « inconnu ».
-- =============================================================================

create or replace function public.classify_return_file(
  p_filename text,
  p_content  text
)
returns table (
  kind       public.return_file_kind,
  reference  text,
  batch_id   uuid,
  confidence text,
  rationale  text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_head    text;
  v_ident   text;
  v_ref     text;
  v_batch   uuid;
  v_b2      boolean := false;
begin
  v_head := split_part(coalesce(p_content, ''), E'\n', 1);
  v_b2   := length(v_head) = 128;

  if v_b2 then
    v_ident := btrim(substring(v_head from 50 for 6));
    if v_ident ~ '^[0-9]+$' then
      select b.id into v_batch
      from public.transmission_batches b
      where b.company_id = v_company
        and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
        and substring(b.number from '[0-9]+$')::bigint = v_ident::bigint
      order by b.created_at desc
      limit 1;
    end if;
  end if;

  v_ref := (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1];

  return query select
    case
      when v_ref = '2111'        then 'message_service'::public.return_file_kind
      when v_ref in ('531','900') then 'rsp'::public.return_file_kind
      else 'inconnu'::public.return_file_kind
    end,
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_ref is not null and v_batch is not null then 'nom de fichier et rattachement au lot'
      when v_ref is not null                          then 'nom de fichier seul'
      when v_batch is not null                        then 'rattachement au lot seul'
      else 'aucun signal exploitable'
    end,
    case
      when not v_b2 then
        'Le contenu ne commence pas par un enregistrement de 128 caractères : il n''a pas la forme d''un fichier B2.'
      when v_batch is null then
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
      else
        format('En-tête B2 lisible, identification « %s », rattachée au lot émis correspondant.', v_ident)
    end;
end
$$;

revoke all on function public.classify_return_file(text, text) from public, anon;
grant execute on function public.classify_return_file(text, text) to authenticated, service_role;
