-- =============================================================================
-- 20260915220000_message_service_signe
-- Un message de service SIGNÉ se reconnaît à son code rejet.
-- Rollback : supabase/rollback/20260915220000_message_service_signe.sql
--
-- POURQUOI
--
-- Le 15/09/2026, les tests 6.9.1.2 et 6.9.1.4 de VALID-PTV-001 v1.06 ont
-- provoqué les deux 4000 attendus. Le frontal de Validation les a envoyés
-- SIGNÉS — « Content-Type: application/x-pkcs7-mime; smime-type=signed-data »
-- — comme ETS-DT-001 § 5.1.1.2 le prévoit pour un rejet de chiffrement : la
-- description « SERVICE/REJET_CHIFFREMENT » est dans l'entité signée, pas dans
-- les en-têtes du message. Le classement ne lisait que ceux-ci (RG_PR600) :
-- les deux 4000 sont entrés en « inconnu », et ni la reprise ni le renvoi ne
-- pouvaient suivre.
--
-- RG_PR602 donne l'autre signal : « le motif du rejet est systématiquement
-- référencé par un code rejet présent dans le 4e sous-champ du subject ». Ce
-- code a quatre chiffres ; le 4e sous-champ de notre sujet aller, lui, porte
-- un nombre de factures sur cinq. Un retour qui cite l'un de nos envois en
-- In-Reply-To (RG_PR601) et porte un tel code est donc un message de service.
--
-- Seule la fonction de classement change : aucune donnée n'est modifiée. Un
-- retour déjà importé garde sa classe — son brut, immuable, reste la preuve.
-- =============================================================================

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
  v_desc    text := upper(btrim(coalesce(p_headers ->> 'Content-Description', '')));
  v_service boolean;
  v_code    text;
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

  -- RG_PR600 : « SERVICE » en premier sous-champ de la description. Un rejet
  -- de chiffrement signé la cache dans son entité signée : il se reconnaît
  -- alors à son code rejet (RG_PR602), quatre chiffres au 4e sous-champ du
  -- sujet, pourvu qu'il cite l'un de nos envois (RG_PR601).
  v_service := split_part(v_desc, '/', 1) = 'SERVICE'
            or (v_par = 'In-Reply-To'
                and coalesce(app.service_message_code(p_headers), '') ~ '^[0-9]{4}$');
  v_code    := case when v_service then app.service_message_code(p_headers) end;
  if v_code is not null and v_code !~ '^[0-9]{3,4}$' then
    v_code := null;
  end if;

  v_ref := coalesce(
    v_code,
    (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1]);

  return query select
    coalesce(
      v_notice,
      case
        when v_service              then 'message_service'::public.return_file_kind
        when v_ref = '2111'         then 'message_service'::public.return_file_kind
        when v_ref in ('531','900') then 'rsp'::public.return_file_kind
        else 'inconnu'::public.return_file_kind
      end),
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_notice is not null and v_batch is not null then v_par || ' et rapport d''acheminement'
      when v_notice is not null                          then 'rapport d''acheminement seul'
      when v_service and v_batch is not null and v_desc = '' then v_par || ' et code rejet du sujet'
      when v_service and v_batch is not null             then v_par || ' et description de contenu'
      when v_service                                     then 'description de contenu seule'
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
      when v_service then
        format('Message de service « %s » (ETS-DT-001 RG_PR600), code rejet %s (RG_PR602, 4e sous-champ du sujet)%s%s.',
               coalesce(nullif(split_part(v_desc, '/', 2), ''),
                        case when lower(coalesce(p_headers ->> 'Content-Type', '')) like '%signed-data%'
                             then 'signé : sa description est dans l''entité signée'
                             else 'type non précisé' end),
               coalesce(v_code, 'absent du sujet'),
               case when left(coalesce(v_code, ''), 1) = '4' then ' — rejet de chiffrement' else '' end,
               case when v_par = 'In-Reply-To' then format(', rattaché par le sujet du message aller « %s »', v_reply)
                    when v_reply <> '' then format(', mais aucune transmission ne porte le sujet « %s »', v_reply)
                    else '' end)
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
  'Classe un retour et le rattache à son lot. Reconnaît d''abord les avis de remise et de non-remise, puis les messages de service par leur description de contenu (ETS-DT-001 RG_PR600) ou, pour un message signé qui la cache, par le code rejet à quatre chiffres du 4e sous-champ du sujet quand le retour cite l''un de nos envois (RG_PR601, RG_PR602) ; enfin les références dans le nom de fichier. Le rattachement par In-Reply-To prime.';
