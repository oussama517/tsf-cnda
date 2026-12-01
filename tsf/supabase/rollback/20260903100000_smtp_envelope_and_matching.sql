-- =============================================================================
-- Rollback de 20260903100000_smtp_envelope_and_matching.
--
-- Rend aux trois fonctions leur signature antérieure et retire les fonctions
-- d'enveloppe.
--
-- LES COLONNES AJOUTÉES SONT CONSERVÉES. Les retirer détruirait les enveloppes
-- déjà mémorisées, c'est-à-dire précisément ce qui permet de rapprocher les
-- retours d'envois passés. Une colonne en trop ne gêne aucun appelant ; une
-- enveloppe perdue ne se reconstitue pas.
-- =============================================================================

drop function if exists public.import_return_file(
  text, text, public.return_file_kind, text, text, jsonb);
drop function if exists public.classify_return_file(text, text, text);
drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status,
  text, text, text, text, text, text, jsonb);
drop function if exists public.b2_smtp_envelope(uuid);
drop function if exists app.new_compostage();

drop index if exists public.transmissions_compostage_unique;
drop index if exists public.transmissions_smtp_subject_idx;
drop index if exists public.return_files_in_reply_to_idx;

create or replace function public.record_transmission_attempt(
  p_batch_id          uuid,
  p_transport         public.transmission_transport,
  p_status            public.transmission_attempt_status,
  p_remote_message_id text default '',
  p_error_code        text default '',
  p_error_message     text default '',
  p_idempotency_key   text default ''
)
returns public.transmissions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_file     public.transmission_files;
  v_blocking integer;
  v_next     integer;
  v_key      text := btrim(coalesce(p_idempotency_key, ''));
  v_row      public.transmissions;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select f.* into v_file
  from public.transmission_files f
  join public.transmission_batches b on b.id = f.batch_id
  where f.batch_id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'no B2 file has been produced for this batch'
      using errcode = 'P0002', hint = 'b2_file_missing';
  end if;

  -- IDEMPOTENCE : le même appel rejoué rend la même tentative, sans en créer
  -- une seconde. C'est ce qui rend un worker sûr après une coupure.
  if v_key <> '' then
    select * into v_row from public.transmissions t
    where t.batch_id = p_batch_id and t.idempotency_key = v_key;
    if found then
      return v_row;
    end if;
  end if;

  if p_status = 'accepte' then
    -- ANTI-DOUBLON : le Frontal ne doit pas recevoir deux fois le même lot, et
    -- son rang ne peut pas resservir avant 160 jours. Une reprise passe par
    -- `repackage_batch()`, qui fabrique un lot neuf.
    if exists (
      select 1 from public.transmissions t
      where t.batch_id = p_batch_id
        and t.status = 'accepte'
        and t.content_sha256 = v_file.sha256
    ) then
      raise exception 'this file has already been transmitted'
        using errcode = '23505', hint = 'already_transmitted';
    end if;

    select count(*) into v_blocking
    from public.b2_file_preflight(p_batch_id) where severity = 'error';
    if v_blocking > 0 then
      raise exception 'the B2 file does not pass its preflight checks'
        using errcode = '23514', hint = 'preflight_failed';
    end if;
  end if;

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, error_code, error_message, idempotency_key, retryable,
    completed_at
  )
  values (
    v_company, p_batch_id, p_transport, v_next, p_status, v_file.sha256,
    coalesce(p_remote_message_id, ''), coalesce(p_error_code, ''),
    coalesce(p_error_message, ''), v_key,
    -- Le défaut est « non » : on ne relance pas sur une erreur qu'on ne
    -- comprend pas.
    p_status <> 'accepte' and exists (
      select 1 from public.transmission_retryable_errors e
      where e.error_code = coalesce(p_error_code, '')),
    now()
  )
  returning * into v_row;

  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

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

  -- Identification de fichier, type 000 positions 50-55. C'est le seul lien que
  -- le format garantisse entre un retour et le lot auquel il répond.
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

  -- Référence lue dans le NOM du fichier. Heuristique : la boîte aux lettres
  -- nomme ses retours, mais aucun document du dossier ne fixe ce nommage.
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

create or replace function public.import_return_file(
  p_filename  text,
  p_content   text,
  p_kind      public.return_file_kind default null,
  p_reference text default ''
)
returns public.return_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_sha     text;
  v_guess   record;
  v_kind    public.return_file_kind;
  v_ref     text;
  v_invoice uuid;
  v_row     public.return_files;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if coalesce(btrim(p_content), '') = '' then
    raise exception 'an empty return file carries nothing'
      using errcode = '22023', hint = 'empty_return_file';
  end if;

  v_sha := encode(extensions.digest(p_content, 'sha256'), 'hex');

  select * into v_row from public.return_files r
  where r.company_id = v_company and r.sha256 = v_sha;
  if found then
    return v_row;                 -- déjà relevé : rien à recréer
  end if;

  select * into v_guess from public.classify_return_file(p_filename, p_content);

  v_kind := coalesce(p_kind, v_guess.kind, 'inconnu');
  v_ref  := coalesce(nullif(coalesce(p_reference, ''), ''), v_guess.reference, '');

  -- Une facture n'est rattachée que si le lot n'en porte qu'une seule.
  if v_guess.batch_id is not null
     and (select count(*) from public.transmission_batch_invoices bi
          where bi.batch_id = v_guess.batch_id) = 1 then
    select bi.invoice_id into v_invoice
    from public.transmission_batch_invoices bi
    where bi.batch_id = v_guess.batch_id;
  end if;

  insert into public.return_files
    (company_id, kind, reference, filename, content, sha256, batch_id, invoice_id)
  values (v_company, v_kind, v_ref, p_filename, p_content, v_sha,
          v_guess.batch_id, v_invoice)
  returning * into v_row;

  return v_row;
end
$$;

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text) to authenticated, service_role;
revoke all on function public.classify_return_file(text, text) from public, anon;
grant execute on function public.classify_return_file(text, text) to authenticated, service_role;
revoke all on function public.import_return_file(text, text, public.return_file_kind, text) from public, anon;
grant execute on function public.import_return_file(text, text, public.return_file_kind, text) to authenticated, service_role;
