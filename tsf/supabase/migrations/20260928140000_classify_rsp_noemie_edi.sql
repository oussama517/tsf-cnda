-- =============================================================================
-- 20260928140000_classify_rsp_noemie_edi
-- Classement des retours : reconnaître le RSP NOEMIE (corps EDI en BASE64).
-- Rollback : supabase/rollback/20260928140000_classify_rsp_noemie_edi.sql
--
-- POURQUOI CE LOT
--
-- Le RSP de rejet du flux témoin LOT-2026-027 (reçu le 28/09/2026) est arrivé en
-- corps « Application/EDI-consent », encodé en BASE64, avec la référence NOEMIE
-- 900 DANS le contenu décodé — pas dans le nom du fichier. classify_return_file
-- ne lisait la référence que dans le NOM du fichier et ne décodait pas le corps :
-- le retour est donc resté « inconnu » (FAMILLE_INCONNUE), non rattaché à son lot.
--
-- Conséquence pour les flux réémis (témoin corrigé, puis les 24 cas) : sans ce
-- correctif, leurs RSP 900 (et les accusés qui suivent la même forme) resteraient
-- eux aussi non classés et non rattachés.
--
-- CE QUE LE CORRECTIF LIT, ET D'OÙ ÇA VIENT
--
-- Décodage : quand le message porte « Content-Transfer-Encoding: BASE64 » et une
-- famille EDI/NOEMIE/RSP, on décode le corps pour lire le B2 de retour.
--
-- Signaux, lus sur le RSP réel du 28/09/2026 (aucune position numérique devinée
-- d'un document absent : ce sont des motifs de texte, ancrés sur des marqueurs) :
--   · Référence : l'en-tête type 000 du RSP porte « RJCT<indicatif 4><date 6>
--     <référence 3> » — ex. « RJCTIRAA280926900 ». Motif : RJCT[A-Z]{4}[0-9]{6}([0-9]{3}).
--     « RJCT » = rejet (référence 900). À défaut, on retombe sur la référence
--     nommée dans le NOM du fichier (message de service 2111, etc.).
--   · Lot d'origine : le segment « @08<seq 3><date 6><identifiant fichier 3> »
--     cite la facture/lot de l'aller — ex. « @08003250926027 » → identifiant 027.
--     Motif : @08[0-9]{3}[0-9]{6}([0-9]{3}). À défaut, l'identification fichier
--     du type 000 (pos 50-55), comme avant, pour un retour en forme d'aller.
--
-- LIMITE ASSUMÉE. Un retour DÉJÀ importé ne se reclasse pas : return_files est
-- immutable (trigger return_files_immutable ; le brut est la pièce du dossier).
-- Ce correctif ne vaut donc que pour les imports À VENIR (les flux réémis). Le
-- RSP du 28/09 reste « inconnu » dans sa ligne figée ; son décodage manuel a été
-- archivé à côté du brut. Le classement fin des variantes (531, rejet vs
-- signalement sous 900) reste TODO_GIE_VALIDATION tant que l'ETS-DT-003 manque.
--
-- PORTÉE. Remplacement d'UNE fonction (create or replace), aucune structure,
-- aucune donnée, aucun reset.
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
  v_company   uuid := app.current_company_id();
  v_raw       text := coalesce(p_content, '');
  v_effective text;
  v_head      text;
  v_ident     text;
  v_ref       text;
  v_batch     uuid;
  v_b2        boolean := false;
  v_decode    boolean := false;
  v_edi       text;
  v_aller_id  text;
begin
  -- Un RSP NOEMIE arrive en corps EDI encodé BASE64 : on décode pour lire le B2
  -- de retour. Un message en clair (ou un retour déjà décodé) est lu tel quel.
  v_effective := v_raw;
  if v_raw ~* 'content-transfer-encoding:[ \t]*base64'
     and (v_raw ~* 'application/edi' or v_raw ~* 'noemie' or v_raw ~* 'rsp') then
    begin
      -- Le corps suit la première ligne vide ; BASE64 ignore les blancs.
      v_edi := regexp_replace(v_raw, '^.*?\r?\n\r?\n', '');
      v_edi := regexp_replace(v_edi, '\s', '', 'g');
      if v_edi <> '' then
        v_effective := convert_from(decode(v_edi, 'base64'), 'LATIN1');
        v_decode := true;
      end if;
    exception when others then
      v_effective := v_raw;   -- décodage impossible : on garde le brut
    end;
  end if;

  v_head := split_part(v_effective, E'\n', 1);
  v_b2   := length(v_head) >= 128 and substring(v_head from 1 for 3) ~ '^[0-9]{3}$';

  -- Lot d'origine.
  -- (a) RSP NOEMIE : segment « @08<seq><date><identifiant fichier> ».
  v_aller_id := (regexp_match(v_effective, '@08[0-9]{3}[0-9]{6}([0-9]{3})'))[1];
  -- (b) sinon, retour en forme d'aller : identification fichier, type 000 pos 50-55.
  if v_aller_id is null and v_b2 then
    v_ident := btrim(substring(v_head from 50 for 6));
    if v_ident ~ '^[0-9]+$' then v_aller_id := v_ident; end if;
  end if;
  if v_company is not null and v_aller_id ~ '^[0-9]+$' then
    select b.id into v_batch
    from public.transmission_batches b
    where b.company_id = v_company
      and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
      and substring(b.number from '[0-9]+$')::bigint = v_aller_id::bigint
    order by b.created_at desc
    limit 1;
  end if;

  -- Référence NOEMIE.
  -- (a) en-tête de rejet : « RJCT<indicatif 4><date 6><référence 3> ».
  v_ref := (regexp_match(v_head, 'RJCT[A-Z]{4}[0-9]{6}([0-9]{3})'))[1];
  -- (b) sinon, référence nommée dans le NOM du fichier.
  if v_ref is null then
    v_ref := (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1];
  end if;

  return query select
    case
      when v_ref = '2111'         then 'message_service'::public.return_file_kind
      when v_ref in ('531','900') then 'rsp'::public.return_file_kind
      else 'inconnu'::public.return_file_kind
    end,
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_ref is not null and v_batch is not null then 'en-tête de retour et rattachement au lot'
      when v_ref is not null                          then 'en-tête de retour ou nom de fichier'
      when v_batch is not null                        then 'rattachement au lot seul'
      else 'aucun signal exploitable'
    end,
    case
      when v_decode and v_ref is not null and v_batch is not null then
        format('Corps EDI décodé ; référence %s lue à l''en-tête, lot d''origine « %s » rattaché.',
               v_ref, coalesce(v_aller_id, ''))
      when v_decode and v_ref is not null then
        format('Corps EDI décodé ; référence %s lue à l''en-tête, aucun lot émis ne porte le rang « %s ».',
               v_ref, coalesce(v_aller_id, ''))
      when v_decode then
        'Corps EDI décodé, mais ni référence ni lot d''origine reconnus : contenu conservé.'
      when not v_b2 then
        'Le contenu ne commence pas par un enregistrement de 128 caractères : il n''a pas la forme d''un fichier B2.'
      when v_batch is null then
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
      else
        format('En-tête B2 lisible, identification « %s », rattachée au lot émis correspondant.', coalesce(v_ident, ''))
    end;
end
$$;

comment on function public.classify_return_file(text, text) is
  'Proposition de classement d''un fichier retour. Décode le corps EDI BASE64 des RSP NOEMIE et lit la référence (RJCT → 900) et le lot d''origine (@08…) sur des marqueurs de texte, jamais sur une position devinée d''un document absent ; retombe sur le nom de fichier et l''identification fichier (pos 50-55) sinon. Rend « inconnu » plutôt qu''une hypothèse. Ne reclasse pas un retour déjà importé : return_files est immutable.';

revoke all on function public.classify_return_file(text, text) from public, anon;
grant execute on function public.classify_return_file(text, text) to authenticated, service_role;
