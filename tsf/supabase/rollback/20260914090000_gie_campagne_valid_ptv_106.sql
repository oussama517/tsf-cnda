-- =============================================================================
-- Rollback de 20260914090000_gie_campagne_valid_ptv_106.
--
-- Retire le référentiel, la trace et les contrôles de la campagne, et rend à
-- `classify_return_file` sa version précédente (20260903150000), qui ne
-- reconnaissait les messages de service que par le nom de fichier.
--
-- Les lignes VALIDATION de l'annuaire retrouvent leur citation v1.05.
--
-- Données perdues : la trace de campagne et les certificats révoqués de test.
-- Les sociétés configurées pour la campagne gardent leur profil — ce sont des
-- données, pas du schéma.
-- =============================================================================

drop view if exists public.gie_campaign_trace;
drop function if exists public.gie_campaign_readiness_by_test();
drop function if exists public.gie_campaign_checks(text, uuid);
drop function if exists public.gie_campaign_configure_company(text, text, text, text);
drop function if exists public.gie_campaign_confirm(uuid, text);
drop function if exists public.gie_campaign_record_send_run(text, uuid, text, text, text, text, boolean, boolean, text, text, text, text, text, boolean, text, text, text);
drop function if exists public.gie_campaign_record_directory_run(text, text, text, text, boolean, text);
drop function if exists public.gie_campaign_certificat_impose(text, text);
drop function if exists public.import_gie_campaign_revoked_certificate(text, text, text, text, text, timestamptz, timestamptz, text);

drop trigger if exists gie_campaign_runs_immutable on public.gie_campaign_runs;
drop function if exists app.gie_campaign_runs_append_only();
drop trigger if exists gie_campaign_imposed_certificates_immutable on public.gie_campaign_imposed_certificates;
drop function if exists app.forbid_imposed_certificate_mutation();

drop table if exists public.gie_campaign_runs;
drop table if exists public.gie_campaign_imposed_certificates;
drop table if exists public.gie_campaign_tests;
drop table if exists public.gie_campaign_parameters;
drop table if exists public.gie_vl_mailboxes;

update public.gie_directory_endpoints
   set dn_template = 'cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr',
       source      = 'VALID-PTV-001 v1.05 § 5.6'
 where id = 'validation_revocation';
update public.gie_directory_endpoints
   set source = 'VALID-PTV-001 v1.05 § 5.5'
 where id = 'validation_certificat';

-- La version précédente du classement, recopiée de 20260903150000.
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

drop function if exists app.service_message_code(jsonb);
