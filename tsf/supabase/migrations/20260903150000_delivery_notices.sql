-- =============================================================================
-- 20260903150000_delivery_notices
-- Les avis de remise et de non-remise deviennent une famille de retours à part
-- entière, et un lot non remis cesse de ressembler à un lot en attente.
-- Rollback : supabase/rollback/20260903150000_delivery_notices.sql
--
-- POURQUOI CETTE FAMILLE COMPTE PLUS QUE LES AUTRES POUR NOUS
--
-- Il n'y a pas d'ARL pour les « autres PS ». ETS-DT-001 § 3.1 le dit — « il n'y
-- a pas d'émission d'ARL par les AMO. Il est donc fortement recommandé pour
-- cette catégorie de mettre en œuvre les avis de remise et de non-remise » —
-- ETS-DT-003 § 4 le répète, et VALID-PTV-001 figure 4 le note en passant.
--
-- L'avis est donc notre SEULE preuve d'acheminement. § 4.1.6 en fait d'ailleurs
-- une obligation d'émission : « Un avis de non-remise du message SMTP est
-- systématiquement demandé au réseau de messagerie (RFC 1891, 1893 et 1894). »
--
-- CE QUI SE SERAIT PASSÉ SANS CELA
--
-- Un lot jamais remis serait resté indéfiniment en « attente_rsp », strictement
-- indistinguable d'un lot en cours de liquidation. Personne ne s'en serait
-- aperçu avant que le paiement ne vienne pas. ETS-DT-003 § 4 le dit sans
-- détour : pour les autres PS, « l'absence de flux RSP […] indique qu'il y a un
-- problème ».
--
-- Deux obstacles s'ajoutaient. L'énumération des familles ne connaissait que le
-- message de service, le RSP et l'inconnu. Et `classify_return_file()` exigeait
-- un premier enregistrement de 128 caractères pour reconnaître quoi que ce
-- soit — or un avis est un message MIME, pas un fichier B2. Il serait entré en
-- « inconnu », sans rattachement.
--
-- CE QUI RESTE NON DEVINÉ
--
-- La reconnaissance s'appuie sur les RFC que le document cite, et sur elles
-- seules : un rapport de remise est un message « multipart/report » de type
-- « delivery-status » (RFC 3462), dont le champ « Action » vaut « failed » ou
-- « delivered » (RFC 3464). Aucune forme propre au Réseau SESAM-Vitale n'est
-- supposée ; si le frontal en emploie une autre, le retour entrera en
-- « inconnu » avec son brut conservé, ce qui reste le comportement sûr.
-- =============================================================================

alter type public.return_file_kind add value if not exists 'avis_remise';
alter type public.return_file_kind add value if not exists 'avis_non_remise';

-- ---------------------------------------------------------------------------
-- Reconnaissance d'un avis, à partir de l'en-tête et du corps.
--
-- La fonction rend NULL quand elle ne reconnaît rien : un parseur qui doute
-- répond non, comme le registre des parseurs NOEMIE le fait déjà.
-- ---------------------------------------------------------------------------
create or replace function app.delivery_notice_kind(
  p_headers jsonb,
  p_content text
)
returns public.return_file_kind
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_type   text := lower(coalesce(p_headers ->> 'Content-Type', ''));
  v_desc   text := lower(coalesce(p_headers ->> 'Content-Description', ''));
  v_body   text := lower(coalesce(p_content, ''));
  v_action text;
begin
  -- RFC 3462 : un rapport d'acheminement est un « multipart/report » dont le
  -- paramètre report-type vaut « delivery-status ».
  if v_type not like '%multipart/report%' or v_type not like '%delivery-status%' then
    -- Certaines passerelles n'exposent pas le paramètre dans l'en-tête et se
    -- contentent de la description. On l'accepte, sans aller plus loin.
    if v_desc not like '%delivery-status%' and v_desc not like '%delivery status%' then
      return null;
    end if;
  end if;

  -- RFC 3464 : le champ « Action » du rapport porte le verdict. « failed » est
  -- le seul qui vaille non-remise ; « delayed » n'est pas un échec définitif et
  -- ne doit donc rien conclure.
  v_action := (regexp_match(v_body, 'action\s*:\s*([a-z-]+)'))[1];

  if v_action = 'failed' then
    return 'avis_non_remise';
  elsif v_action = 'delivered' or v_action = 'relayed' then
    return 'avis_remise';
  end if;

  return null;
end
$$;

comment on function app.delivery_notice_kind(jsonb, text) is
  'Reconnaît un avis de remise ou de non-remise à partir des RFC 3462 et 3464, que l''ETS-DT-001 § 4.1.6 cite. Rend NULL en cas de doute : le retour entre alors en « inconnu », son brut conservé.';

-- ---------------------------------------------------------------------------
-- Le classement reconnaît la famille avant de chercher un en-tête B2.
--
-- L'ordre importe : un avis n'a pas d'enregistrement de 128 caractères, et
-- l'ancienne chaîne le rejetait donc en « inconnu » avant même de l'examiner.
-- ---------------------------------------------------------------------------
drop function if exists public.classify_return_file(text, text, text);

create or replace function public.classify_return_file(
  p_filename    text,
  p_content     text,
  p_in_reply_to text default '',
  p_headers     jsonb default '{}'::jsonb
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
  v_notice  public.return_file_kind;
begin
  -- === 1. Le chemin documenté : le sujet du message aller =================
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

  -- === 3. La famille ======================================================
  --
  -- L'avis passe en premier : il n'a pas d'en-tête B2, et le chercher chez lui
  -- reviendrait à le déclarer inconnu sans l'avoir regardé.
  v_notice := app.delivery_notice_kind(p_headers, p_content);

  v_ref := (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1];

  return query select
    coalesce(
      v_notice,
      case
        when v_ref = '2111'         then 'message_service'::public.return_file_kind
        when v_ref in ('531','900') then 'rsp'::public.return_file_kind
        else 'inconnu'::public.return_file_kind
      end),
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_notice is not null and v_batch is not null then v_par || ' et rapport d''acheminement'
      when v_notice is not null                          then 'rapport d''acheminement seul'
      when v_ref is not null and v_batch is not null     then v_par || ' et nom de fichier'
      when v_batch is not null                           then v_par || ' seul'
      when v_ref is not null                             then 'nom de fichier seul'
      else 'aucun signal exploitable'
    end,
    case
      when v_notice = 'avis_non_remise' then
        'Rapport d''acheminement en échec (RFC 3464, action « failed »). Le message n''est PAS parvenu à la boîte du destinataire.'
      when v_notice = 'avis_remise' then
        'Rapport d''acheminement positif (RFC 3464). Pour un « autres PS », c''est la seule preuve de remise qui existe : il n''y a pas d''ARL.'
      when v_par = 'In-Reply-To' then
        format('Rattaché par le sujet du message aller « %s », comme le prévoit ETS-DT-001 § 3.3.', v_reply)
      when v_par = 'identification de fichier' then
        format('En-tête B2 lisible, identification « %s », rattachée au lot émis correspondant.', v_ident)
      when v_reply <> '' then
        format('Le message cite « %s » en In-Reply-To, mais aucune transmission de cette société ne porte ce sujet.', v_reply)
      when not v_b2 then
        'Ni In-Reply-To exploitable, ni rapport d''acheminement, ni enregistrement B2 de 128 caractères en tête : le contenu est conservé sans rattachement.'
      else
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
    end;
end
$$;

comment on function public.classify_return_file(text, text, text, jsonb) is
  'Classe un retour et le rattache à son lot. Reconnaît les avis de remise et de non-remise avant tout examen d''en-tête B2, un avis n''en ayant pas. Le rattachement par In-Reply-To prime, l''identification de fichier n''étant qu''un recours.';

revoke all on function public.classify_return_file(text, text, text, jsonb) from public, anon;
grant execute on function public.classify_return_file(text, text, text, jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- L'import passe l'en-tête au classement.
-- ---------------------------------------------------------------------------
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
    return v_row;
  end if;

  select * into v_guess
  from public.classify_return_file(p_filename, p_content, v_reply, coalesce(p_headers, '{}'::jsonb));

  v_kind := coalesce(p_kind, v_guess.kind, 'inconnu');
  v_ref  := coalesce(nullif(coalesce(p_reference, ''), ''), v_guess.reference, '');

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

comment on function public.import_return_file(text, text, public.return_file_kind, text, text, jsonb) is
  'Enregistre un retour tel qu''il a été reçu, en-tête compris, et le rattache à son lot. Idempotente par empreinte du contenu. Le brut est conservé avant toute tentative d''analyse.';

revoke all on function public.import_return_file(text, text, public.return_file_kind, text, text, jsonb) from public, anon;
grant execute on function public.import_return_file(text, text, public.return_file_kind, text, text, jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Un lot non remis se distingue enfin d'un lot en attente.
--
-- L'ordre de lecture suit celui qu'impose ETS-DT-001 § 3.1 : « il convient de
-- traiter dans l'ordre les avis de non-remise, signalant les erreurs de
-- transmission ; les messages de services indiquant les erreurs de format ; les
-- ARL » — ces derniers sans objet pour nous.
-- ---------------------------------------------------------------------------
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
  -- Un avis de non-remise prime sur tout retour ultérieur : si le message n'est
  -- pas parvenu, ce qui a pu suivre ne concerne pas ce lot.
  non_remise as (
    select 1 from public.return_files r
    where r.batch_id = p_batch_id and r.kind = 'avis_non_remise'
  ),
  dernier_retour as (
    select r.kind, r.reference from public.return_files r
    where r.batch_id = p_batch_id
      and r.kind not in ('avis_remise', 'avis_non_remise')
    order by r.received_at desc, r.created_at desc, r.id desc limit 1
  ),
  remise as (
    select 1 from public.return_files r
    where r.batch_id = p_batch_id and r.kind = 'avis_remise'
  )
  select case
    when (select count(*) from public.transmission_files f where f.batch_id = p_batch_id) = 0
      then 'prepare'
    when not exists (select 1 from derniere_tentative)
      then 'fichier_produit'
    when (select status from derniere_tentative) <> 'accepte'
      then 'erreur_transport'
    when exists (select 1 from non_remise)
      then 'non_remis'
    when (select kind from dernier_retour) = 'message_service'
      then 'message_de_service'
    when (select reference from dernier_retour) = '531'
      then 'paye'
    when (select reference from dernier_retour) = '900'
      then 'rejet_ou_signalement'
    when exists (select 1 from dernier_retour)
      then 'retour_a_classer'
    when exists (select 1 from remise)
      then 'remis_attente_rsp'
    else 'attente_rsp'
  end;
$$;

comment on function app.batch_teletransmission_status(uuid) is
  'Statut dérivé d''un lot. « non_remis » prime sur tout : le message n''est pas parvenu, et pour un « autres PS » aucun ARL ne viendra le dire autrement. « remis_attente_rsp » distingue un lot dont la remise est prouvée d''un lot dont on ignore encore s''il est arrivé.';
