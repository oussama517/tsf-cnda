-- =============================================================================
-- Rollback de 20260903150000_delivery_notices.
--
-- Retire la reconnaissance des avis de remise et de non-remise, et rend au
-- statut d'un lot sa lecture d'avant.
--
-- LES DEUX VALEURS D'ÉNUMÉRATION SONT CONSERVÉES. PostgreSQL ne sait pas
-- retirer une valeur d'un type énuméré sans le recréer, ce qui supposerait de
-- réécrire toutes les colonnes qui l'emploient. Une valeur inutilisée ne gêne
-- personne ; une colonne réécrite, si.
--
-- Ce retour arrière rend un lot non remis à nouveau indiscernable d'un lot en
-- attente de RSP. Il n'existe que pour dénouer une migration.
-- =============================================================================

drop function if exists public.classify_return_file(text, text, text, jsonb);
drop function if exists app.delivery_notice_kind(jsonb, text);

create or replace function public.classify_return_file(
  p_filename    text,
  p_content     text,
  p_in_reply_to text default ''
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
  v_reply   text := btrim(coalesce(p_in_reply_to, ''));
  v_par     text := '';
begin
  -- === 1. Le chemin documenté : le sujet du message aller =================
  --
  -- ETS-DT-001 § 3.3 et § 4.1.1. C'est la seule voie que les documents
  -- décrivent ; les suivantes sont des recours, et se présentent comme tels.
  if v_reply <> '' then
    select t.batch_id into v_batch
    from public.transmissions t
    where t.company_id = v_company and t.smtp_subject = v_reply
    order by t.created_at desc
    limit 1;
    if v_batch is not null then
      v_par := 'In-Reply-To';
    end if;
  end if;

  -- === 2. Recours : l'identification de fichier du type 000 ===============
  v_head := split_part(coalesce(p_content, ''), E'\n', 1);
  v_b2   := length(v_head) = 128;

  if v_batch is null and v_b2 then
    v_ident := btrim(substring(v_head from 50 for 6));
    if v_ident ~ '^[0-9]+$' then
      select b.id into v_batch
      from public.transmission_batches b
      where b.company_id = v_company
        and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
        and substring(b.number from '[0-9]+$')::bigint = v_ident::bigint
      order by b.created_at desc
      limit 1;
      if v_batch is not null then
        v_par := 'identification de fichier';
      end if;
    end if;
  end if;

  -- === 3. La référence =====================================================
  --
  -- Le sujet d'un message de service est « IR/exercice/compostage/code-rejet »
  -- (annexe A3-2) : son dernier segment porte le code, pas un nombre de
  -- factures. On le lit là quand on peut, dans le nom de fichier sinon.
  -- La position documentée de la référence est le champ NOE-NRM de l'entité 000
  -- du RSP (ETS-DT-003 § 4.2.4.2), dont les offsets appartiennent à la norme
  -- NOEMIE-PS, non fournie. En attendant, le nom de fichier reste une
  -- heuristique — assumée comme telle, et sans effet sur le rattachement, qui
  -- lui suit désormais le chemin documenté.
  v_ref := (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1];

  return query select
    case
      when v_ref = '2111'         then 'message_service'::public.return_file_kind
      when v_ref in ('531','900') then 'rsp'::public.return_file_kind
      else 'inconnu'::public.return_file_kind
    end,
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_ref is not null and v_batch is not null then v_par || ' et nom de fichier'
      when v_batch is not null                       then v_par || ' seul'
      when v_ref is not null                         then 'nom de fichier seul'
      else 'aucun signal exploitable'
    end,
    case
      when v_par = 'In-Reply-To' then
        format('Rattaché par le sujet du message aller « %s », comme le prévoit ETS-DT-001 § 3.3.', v_reply)
      when v_par = 'identification de fichier' then
        format('En-tête B2 lisible, identification « %s », rattachée au lot émis correspondant.', v_ident)
      when v_reply <> '' then
        format('Le message cite « %s » en In-Reply-To, mais aucune transmission de cette société ne porte ce sujet.', v_reply)
      when not v_b2 then
        'Ni In-Reply-To exploitable, ni enregistrement B2 de 128 caractères en tête : le contenu est conservé sans rattachement.'
      else
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
    end;
end
$$;

create or replace function public.import_return_file(
  p_filename    text,
  p_content     text,
  p_kind        public.return_file_kind default null,
  p_reference   text default '',
  p_in_reply_to text default '',
  p_headers     jsonb default '{}'::jsonb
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
  v_reply   text := btrim(coalesce(p_in_reply_to, ''));
  v_row     public.return_files;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if btrim(coalesce(p_content, '')) = '' then
    raise exception 'an empty return file carries nothing'
      using errcode = '23514', hint = 'empty_return_file';
  end if;

  v_sha := encode(extensions.digest(p_content, 'sha256'), 'hex');

  -- IDEMPOTENCE : relever deux fois la même boîte ne crée pas deux retours.
  select * into v_row from public.return_files r
  where r.company_id = v_company and r.sha256 = v_sha;
  if found then
    return v_row;                 -- déjà relevé : rien à recréer
  end if;

  select * into v_guess from public.classify_return_file(p_filename, p_content, v_reply);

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
    (company_id, kind, reference, filename, content, sha256, batch_id, invoice_id,
     in_reply_to, smtp_headers)
  values (v_company, v_kind, v_ref, p_filename, p_content, v_sha,
          v_guess.batch_id, v_invoice, v_reply, coalesce(p_headers, '{}'::jsonb))
  returning * into v_row;

  return v_row;
end
$$;

create or replace function app.batch_teletransmission_status(p_batch_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
  with derniere_tentative as (
    select t.status from public.transmissions t
    where t.batch_id = p_batch_id
    order by t.attempt_number desc limit 1
  ),
  dernier_retour as (
    select r.kind, r.reference from public.return_files r
    where r.batch_id = p_batch_id
    order by r.received_at desc, r.created_at desc, r.id desc limit 1
  )
  select case
    when (select count(*) from public.transmission_files f where f.batch_id = p_batch_id) = 0
      then 'prepare'
    when not exists (select 1 from derniere_tentative)
      then 'fichier_produit'
    when (select status from derniere_tentative) <> 'accepte'
      then 'erreur_transport'
    when (select kind from dernier_retour) = 'message_service'
      then 'message_de_service'
    when (select reference from dernier_retour) = '531'
      then 'paye'
    when (select reference from dernier_retour) = '900'
      then 'rejet_ou_signalement'
    when exists (select 1 from dernier_retour)
      then 'retour_a_classer'
    else 'attente_rsp'
  end;
$$;

revoke all on function public.classify_return_file(text, text, text) from public, anon;
grant execute on function public.classify_return_file(text, text, text) to authenticated, service_role;
