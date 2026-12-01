-- =============================================================================
-- 20260928150000_classify_rsp_noemie_4args
-- Classement des retours (fonction ACTIVE 4 arguments) : reconnaître le RSP
-- NOEMIE dont le corps EDI est encodé BASE64 et dont la référence est DANS le
-- contenu, pas dans le nom du fichier.
-- Rollback : supabase/rollback/20260928150000_classify_rsp_noemie_4args.sql
--
-- POURQUOI. La migration 20260928140000 a corrigé la surcharge héritée
-- classify_return_file(text, text) — mais l'import vivant appelle la surcharge
-- classify_return_file(text, text, text, jsonb) (In-Reply-To + en-têtes). C'est
-- ELLE qui classait le RSP de rejet de LOT-2026-027 en « inconnu » : pas
-- d'In-Reply-To, contenu = e-mail brut à corps BASE64, référence 900 dans le B2
-- décodé. On applique ici la même lecture qu'en 140000, dans la bonne fonction.
--
-- CE QUE LE CORRECTIF AJOUTE (sur des marqueurs de texte, aucune position
-- devinée d'un document absent ; signaux lus sur le RSP réel du 28/09/2026) :
--   · Décodage du corps EDI BASE64 (Content-Transfer-Encoding + Application/EDI
--     ou Content-Description NOEMIE/RSP).
--   · Référence : en-tête type 000 « RJCT<indicatif 4><date 6><référence 3> »
--     (RJCT = rejet → 900). Repli : nom de fichier.
--   · Lot d'origine : segment « @08<seq 3><date 6><identifiant fichier 3> ».
--     Repli : identification fichier du type 000 (pos 50-55).
-- Les chemins existants (avis de remise/non-remise, message de service par sa
-- description, rattachement par In-Reply-To) sont conservés et priment.
--
-- LIMITE. Un retour DÉJÀ importé ne se reclasse pas (return_files immutable) :
-- ne vaut que pour les imports à venir (flux réémis). 531 et la distinction
-- rejet/signalement sous 900 restent TODO_GIE_VALIDATION (ETS-DT-003 absent).
--
-- PORTÉE. create or replace d'UNE fonction ; aucune structure, donnée ni reset.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.classify_return_file(p_filename text, p_content text, p_in_reply_to text DEFAULT ''::text, p_headers jsonb DEFAULT '{}'::jsonb)
 RETURNS TABLE(kind return_file_kind, reference text, batch_id uuid, confidence text, rationale text)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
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
  v_effective text;
  v_edi     text;
  v_aller_id text;
  v_decode  boolean := false;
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

  -- === 2. Recours : le contenu du retour ==================================
  -- Un RSP NOEMIE arrive en corps EDI encodé BASE64 : on le décode pour lire le
  -- B2 de retour. Un message en clair (avis, message de service) est lu tel quel.
  v_effective := coalesce(p_content, '');
  if v_effective ~* 'content-transfer-encoding:[ \t]*base64'
     and (v_effective ~* 'application/edi'
          or lower(coalesce(p_headers ->> 'Content-Type', '')) ~ 'application/edi'
          or v_desc ~ 'NOEMIE' or v_desc ~ 'RSP') then
    begin
      -- Le corps suit la première ligne vide ; BASE64 ignore les blancs.
      v_edi := regexp_replace(v_effective, '^.*?\r?\n\r?\n', '');
      v_edi := regexp_replace(v_edi, '\s', '', 'g');
      if v_edi <> '' then
        v_effective := convert_from(decode(v_edi, 'base64'), 'LATIN1');
        v_decode := true;
      end if;
    exception when others then
      v_effective := coalesce(p_content, '');   -- décodage impossible : brut gardé
    end;
  end if;

  v_head := split_part(v_effective, E'\n', 1);
  v_b2   := length(v_head) >= 128 and substring(v_head from 1 for 3) ~ '^[0-9]{3}$';

  if v_batch is null then
    -- (a) RSP NOEMIE : segment « @08<seq><date><identifiant fichier> » cite l'aller.
    v_aller_id := (regexp_match(v_effective, '@08[0-9]{3}[0-9]{6}([0-9]{3})'))[1];
    -- (b) sinon, identification de fichier du type 000, positions 50-55.
    if v_aller_id is null and v_b2 then
      v_ident := btrim(substring(v_head from 50 for 6));
      if v_ident ~ '^[0-9]+$' then v_aller_id := v_ident; end if;
    end if;
    if v_aller_id ~ '^[0-9]+$' then
      select b.id into v_batch
      from public.transmission_batches b
      where b.company_id = v_company
        and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
        and substring(b.number from '[0-9]+$')::bigint = v_aller_id::bigint
      order by b.created_at desc
      limit 1;
      if v_batch is not null then
        v_par := case when v_decode then 'référence de facture du RSP'
                      else 'identification de fichier' end;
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

  -- Référence NOEMIE : code du message de service ; sinon l'en-tête de rejet du
  -- RSP décodé (« RJCT<indicatif 4><date 6><référence 3> » → 900) ; sinon le nom.
  v_ref := coalesce(
    v_code,
    (regexp_match(v_head, 'RJCT[A-Z]{4}[0-9]{6}([0-9]{3})'))[1],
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
      when v_par = 'référence de facture du RSP' then
        format('Corps EDI (RSP NOEMIE) décodé ; rattaché au lot d''origine « %s »%s.',
               coalesce(v_aller_id, ''),
               case when v_ref is not null then format(', référence %s', v_ref) else '' end)
      when v_decode and v_ref is not null then
        format('Corps EDI (RSP NOEMIE) décodé ; référence %s lue à l''en-tête, mais aucun lot émis ne porte le rang « %s ».',
               v_ref, coalesce(v_aller_id, ''))
      when v_decode then
        'Corps EDI décodé, mais ni référence ni lot d''origine reconnus : contenu conservé.'
      when v_reply <> '' then
        format('Le message cite « %s » en In-Reply-To, mais aucune transmission de cette société ne porte ce sujet.', v_reply)
      when not v_b2 then
        'Ni In-Reply-To exploitable, ni rapport d''acheminement, ni enregistrement B2 de 128 caractères en tête : le contenu est conservé sans rattachement.'
      else
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
    end;
end
$function$
;
