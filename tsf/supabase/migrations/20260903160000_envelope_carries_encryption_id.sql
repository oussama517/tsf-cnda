-- =============================================================================
-- 20260903160000_envelope_carries_encryption_id
-- L'enveloppe porte aussi l'identifiant de chiffrement, pour que le client SMTP
-- n'ait qu'une seule source à interroger.
-- Rollback : supabase/rollback/20260903160000_envelope_carries_encryption_id.sql
--
-- Le client SMTP construisait son sujet depuis un gabarit d'environnement et
-- son destinataire depuis une variable, pendant que la base savait composer les
-- deux correctement. Deux sources pour un même fait finissent toujours par
-- diverger, et c'est celle qu'on ne teste pas qui part sur le réseau.
--
-- `b2_smtp_envelope()` devient donc la source unique : sujet, description de
-- contenu, adresse AMO, et maintenant identifiant du logiciel de chiffrement.
-- Ce dernier reste vide tant que le GIE ne l'a pas attribué, auquel cas
-- l'en-tête est OMIS — un en-tête présent mais creux vaudrait moins que son
-- absence.
-- =============================================================================

-- Le type de retour change : PostgreSQL ne sait pas le remplacer en place.
drop function if exists public.b2_smtp_envelope(uuid);

create or replace function public.b2_smtp_envelope(p_batch_id uuid)
returns table (
  subject             text,
  compostage          text,
  exercice            text,
  invoice_count       integer,
  content_description text,
  recipient_address   text,
  is_test             boolean,
  encryption_software_id text
)
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_company   public.companies;
  v_batch     public.transmission_batches;
  v_exercice  text;
  v_count     integer;
  v_compost   text := app.new_compostage();
  v_dest      text;
  v_domaine   text;
begin
  select b.* into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;
  select c.* into v_company from public.companies c where c.id = v_batch.company_id;

  -- « exercice » = numéro émetteur du type 000. On le reprend de la même source
  -- que le sérialiseur : deux lectures divergentes rendraient le sujet
  -- irréconciliable avec le fichier qu'il annonce.
  v_exercice := coalesce(
    nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''),
    coalesce(v_company.am_number, ''));
  v_exercice := regexp_replace(v_exercice, '[^0-9]', '', 'g');
  if v_exercice = '' then
    raise exception 'the emitter number is empty, the SMTP subject cannot be composed'
      using errcode = '22023', hint = 'smtp_subject_exercice';
  end if;

  select count(*)::integer into v_count
  from public.transmission_batch_invoices bi where bi.batch_id = p_batch_id;
  if v_count = 0 then
    raise exception 'the batch carries no invoice'
      using errcode = '23514', hint = 'batch_without_invoice';
  end if;

  v_dest := app.b2_company_recipient_number(v_company);

  -- ETS-DT-001 § 4.1.3 : XXYYY@YYY.XX.rss.fr, le grand régime en position 34-35
  -- du type 000 et l'organisme en position 17-19 du type 1. Le numéro composé
  -- porte les deux : caractères 7-8 et 12-14.
  --
  -- « rss.fr » vient du document, ce n'est pas une invention ; il reste
  -- surchargeable, le réseau de recette pouvant employer un autre domaine.
  v_domaine := coalesce(nullif(btrim(coalesce(v_company.b2_settings ->> 'domaine_rsv', '')), ''),
                        'rss.fr');

  return query select
    -- Le « vvvvvv » des cliniques est absent : ETS-DT-001 § 4.1.6.1 le dit
    -- « inexistant pour les flux IR ».
    'IR/' || v_exercice || '/' || v_compost || '/' || lpad(v_count::text, 5, '0'),
    v_compost,
    v_exercice,
    v_count,
    -- ETS-DT-001 § 6.3.2 : les messages de test ne diffèrent des flux réels
    -- QUE par ce champ. La compression n'étant pas encore implémentée, le
    -- suffixe « /Z » ne peut pas être annoncé — l'annoncer à tort vaudrait un
    -- message de service 1031.
    case when v_company.b2_test_mode then 'IRISTEST/B2' else 'IRIS/B2' end,
    substring(v_dest from 7 for 2) || substring(v_dest from 12 for 3)
      || '@' || substring(v_dest from 12 for 3)
      || '.' || substring(v_dest from 7 for 2)
      || '.' || v_domaine,
    v_company.b2_test_mode,
    -- ETS-DT-001 § 4.1.6.1 : porté en en-tête « X-SV_CHIFFREMENT ». Vide tant
    -- que le GIE ne l'a pas attribué, et l'en-tête est alors omis plutôt que
    -- renseigné d'une valeur creuse.
    coalesce(v_company.gie_encryption_software_id, '');
end
$$;

revoke all on function public.b2_smtp_envelope(uuid) from public, anon;
grant execute on function public.b2_smtp_envelope(uuid) to authenticated, service_role;
