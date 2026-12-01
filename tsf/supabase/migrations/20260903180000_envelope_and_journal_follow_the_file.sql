-- =============================================================================
-- 20260903180000_envelope_and_journal_follow_the_file
-- Le sujet compte les factures du FICHIER, et le journal retrouve le fichier
-- depuis n'importe lequel de ses lots.
-- Rollback : supabase/rollback/20260903180000_envelope_and_journal_follow_the_file.sql
--
-- DEUX HYPOTHÈSES QUE LE REGROUPEMENT A RENDUES FAUSSES
--
-- Tant qu'un fichier ne portait qu'un lot, « le lot » et « le fichier » étaient
-- la même chose, et deux fonctions s'en remettaient à cette confusion.
--
-- 1. LE NOMBRE DE FACTURES DU SUJET
--
-- ETS-DT-001 § 4.1.6.1 : « nnnnn » est le « nombre de factures électroniques
-- contenues dans le FICHIER inclus dans le message SMTP », et « le nombre de
-- factures est identique entre l'en-tête SMTP et le nombre de factures du
-- fichier logique de factures ».
--
-- `b2_smtp_envelope()` comptait les factures du lot reçu en paramètre. Sur un
-- fichier groupé, le sujet aurait annoncé moins de factures que le fichier n'en
-- porte — et le Frontal compare précisément ces deux nombres.
--
-- 2. LE FICHIER VU DEPUIS UN LOT NON ANCRE
--
-- `record_transmission_attempt()` cherchait le fichier par
-- `transmission_files.batch_id`, qui ne désigne que le lot d'ancrage.
-- Journaliser un envoi depuis l'un des autres lots aurait échoué sur
-- « aucun fichier produit pour ce lot », alors qu'il en existe un.
--
-- Les deux se corrigent au même endroit : en passant par
-- `transmission_file_batches`, qui dit quels lots un fichier porte.
-- =============================================================================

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

  -- « nnnnn » = « nombre de factures électroniques contenues dans le FICHIER
  -- inclus dans le message SMTP », et « le nombre de factures est identique
  -- entre l'en-tête SMTP et le nombre de factures du fichier logique »
  -- (ETS-DT-001 § 4.1.6.1). Sur un fichier groupé, compter les seules factures
  -- du lot d'ancrage annoncerait moins que ce que le fichier porte.
  select count(*)::integer into v_count
  from public.transmission_batch_invoices bi
  where bi.batch_id = any (
    -- Les lots du fichier auquel ce lot appartient. Avant que le fichier ne
    -- soit produit, il n'y a que ce lot — et c'est correct : le sujet se
    -- calcule alors sur ce qui partira.
    coalesce(
      (select array_agg(fb2.batch_id)
       from public.transmission_file_batches fb1
       join public.transmission_file_batches fb2 on fb2.file_id = fb1.file_id
       where fb1.batch_id = p_batch_id),
      array[p_batch_id]
    )
  );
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

create or replace function public.record_transmission_attempt(
  p_batch_id          uuid,
  p_transport         public.transmission_transport,
  p_status            public.transmission_attempt_status,
  p_remote_message_id text default '',
  p_error_code        text default '',
  p_error_message     text default '',
  p_idempotency_key   text default '',
  p_smtp_subject      text default '',
  p_smtp_message_id   text default '',
  p_smtp_headers      jsonb default '{}'::jsonb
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
  v_subject  text := btrim(coalesce(p_smtp_subject, ''));
  v_compost  text := '';
  v_row      public.transmissions;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  -- Le fichier de ce lot, qu'il en soit l'ancre ou l'un des lots portés. Sur un
  -- fichier groupé, seul le premier lot figure dans `transmission_files.batch_id` ;
  -- chercher par lui seul ferait croire qu'aucun fichier n'a été produit pour
  -- les autres.
  select f.* into v_file
  from public.transmission_files f
  join public.transmission_file_batches fb on fb.file_id = f.id
  where fb.batch_id = p_batch_id and fb.company_id = v_company;
  if not found then
    select f.* into v_file
    from public.transmission_files f
    join public.transmission_batches b on b.id = f.batch_id
    where f.batch_id = p_batch_id and b.company_id = v_company;
  end if;
  if v_file.id is null then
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

  -- Le sujet, quand il est fourni, doit suivre le profil « autres PS ».
  if v_subject <> '' then
    if v_subject !~ '^IR/[0-9]+/[0-9]{19}/[0-9]{5}$' then
      raise exception 'the SMTP subject does not follow the « autres PS » profile: %', v_subject
        using errcode = '22023', hint = 'smtp_subject_malformed';
    end if;
    v_compost := split_part(v_subject, '/', 3);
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

    -- Un envoi réel accepté sans sujet mémorisé serait un envoi dont aucun
    -- retour ne se rattacherait. L'export manuel et le simulateur en sont
    -- dispensés : le premier ne construit pas de message SMTP, le second
    -- n'éprouve que le cycle.
    if p_transport = 'smtp_cnda' and v_subject = '' then
      raise exception 'a real transmission must carry its SMTP subject'
        using errcode = '23514', hint = 'smtp_subject_required';
    end if;

    -- ETS-DT-001 § 4.1.6.1 : « L'identifiant du logiciel de chiffrement doit
    -- figurer dans l'en-tête SMTP ». Il est attribué par le GIE à l'issue des
    -- tests (§ 6.3.1.1). Tant qu'il ne l'est pas, un envoi réel partirait sans
    -- lui — et rien n'empêcherait qu'une valeur plausible soit saisie un soir
    -- de campagne pour « débloquer » un test, puis parte en production.
    if p_transport = 'smtp_cnda'
       and (select c.gie_encryption_software_id from public.companies c
            where c.id = v_company) = '' then
      raise exception 'the GIE encryption software identifier has not been assigned yet'
        using errcode = '23514', hint = 'encryption_id_unassigned';
    end if;
  end if;

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, error_code, error_message, idempotency_key, retryable,
    compostage, smtp_subject, smtp_message_id, smtp_headers,
    completed_at
  )
  values (
    v_company, p_batch_id, p_transport, v_next, p_status, v_file.sha256,
    coalesce(p_remote_message_id, ''), coalesce(p_error_code, ''),
    coalesce(p_error_message, ''), v_key,
    p_status <> 'accepte' and exists (
      select 1 from public.transmission_retryable_errors e
      where e.error_code = coalesce(p_error_code, '')),
    v_compost, v_subject, coalesce(p_smtp_message_id, ''),
    coalesce(p_smtp_headers, '{}'::jsonb),
    now()
  )
  returning * into v_row;

  -- Le lot suit sa tentative : une remise acceptée le fait passer à « envoyé ».
  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

-- ---------------------------------------------------------------------------
-- 3. LE STATUT DU LOT, TROISIÈME ENDROIT.
--
-- `set_transmission_batch_status()` refusait de faire passer un lot à
-- « envoyé » tant qu'aucun fichier ne le désignait comme ancre. Sur un fichier
-- groupé, seul le premier lot serait passé à « envoyé » ; les autres seraient
-- restés « préparé », et la transition aurait échoué depuis le journal.
--
-- Trois endroits portaient la même confusion entre « le lot » et « le
-- fichier ». Elle était invisible tant que les deux se confondaient.
-- ---------------------------------------------------------------------------
create or replace function public.set_transmission_batch_status(
  p_batch_id uuid,
  p_status   public.batch_status
)
returns public.transmission_batches
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch   public.transmission_batches;
  v_allowed public.batch_status[];
begin
  select * into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  if v_batch.status = p_status then
    return v_batch;
  end if;

  v_allowed := case v_batch.status
    when 'prepare' then array['envoye']
    when 'envoye'  then array['accepte', 'rejete']
    else array[]::text[]
  end::public.batch_status[];

  if not (p_status = any (v_allowed)) then
    raise exception 'invalid batch transition % -> %', v_batch.status, p_status
      using errcode = '23514', hint = 'invalid_batch_transition';
  end if;

  if p_status = 'envoye' then
    if v_batch.prepared_at < now() - interval '90 days' then
      raise exception 'a batch older than 90 days is refused by the CNDA frontal server'
        using errcode = '23514', hint = 'batch_too_old';
    end if;
    -- Le fichier de ce lot, qu'il en soit l'ancre ou l'un des lots portés :
    -- sur un fichier groupé, `transmission_files.batch_id` ne désigne que le
    -- premier.
    if not exists (
      select 1 from public.transmission_files f
      where f.batch_id = p_batch_id
         or exists (select 1 from public.transmission_file_batches fb
                    where fb.file_id = f.id and fb.batch_id = p_batch_id)
    ) then
      raise exception 'no B2 file has been produced for this batch'
        using errcode = '23514', hint = 'b2_file_missing';
    end if;
  end if;

  update public.transmission_batches b
     set status  = p_status,
         sent_at = coalesce(b.sent_at, case when p_status = 'envoye' then now() end)
   where b.id = p_batch_id
  returning * into v_batch;

  return v_batch;
end
$$;

-- ---------------------------------------------------------------------------
-- Les lots qui partagent le fichier d'un lot donné.
--
-- Pour un lot seul, c'est lui-même. Cette fonction existe pour que la question
-- « qu'est-il arrivé à ce lot ? » se réponde à l'échelle du FICHIER, qui est ce
-- qui part réellement.
-- ---------------------------------------------------------------------------
create or replace function app.file_batch_ids(p_batch_id uuid)
returns uuid[]
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select array_agg(fb2.batch_id)
     from public.transmission_file_batches fb1
     join public.transmission_file_batches fb2 on fb2.file_id = fb1.file_id
     where fb1.batch_id = p_batch_id),
    array[p_batch_id]);
$$;

comment on function app.file_batch_ids(uuid) is
  'Les lots que porte le fichier de ce lot — lui-même s''il est seul. Une transmission transmet un fichier, pas un lot : les statuts se lisent donc à cette échelle.';


-- ---------------------------------------------------------------------------
-- 4. LE STATUT DÉRIVÉ, QUATRIÈME ENDROIT.
--
-- La machine à états commençait par « aucun fichier ne désigne ce lot, donc il
-- est préparé ». Sur un fichier groupé, les lots portés sans en être l'ancre
-- seraient restés annoncés « préparé » alors qu'ils sont partis — et le tableau
-- de suivi aurait donné à croire qu'il restait des lots à envoyer.
-- ---------------------------------------------------------------------------
create or replace function app.batch_teletransmission_status(p_batch_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
  with lots as (
    select unnest(app.file_batch_ids(p_batch_id)) as id
  ),
  derniere_tentative as (
    select t.status from public.transmissions t
    where t.batch_id in (select id from lots)
    order by t.created_at desc, t.attempt_number desc limit 1
  ),
  -- Un avis de non-remise prime sur tout retour ultérieur : si le message n'est
  -- pas parvenu, ce qui a pu suivre ne concerne pas ce lot.
  non_remise as (
    select 1 from public.return_files r
    where r.batch_id in (select id from lots) and r.kind = 'avis_non_remise'
  ),
  dernier_retour as (
    select r.kind, r.reference from public.return_files r
    where r.batch_id in (select id from lots)
      and r.kind not in ('avis_remise', 'avis_non_remise')
    order by r.received_at desc, r.created_at desc, r.id desc limit 1
  ),
  remise as (
    select 1 from public.return_files r
    where r.batch_id in (select id from lots) and r.kind = 'avis_remise'
  )
  select case
    -- « Un fichier a-t-il été produit pour ce lot ? » — et non « ce lot est-il
    -- l'ancre d'un fichier ? ». Sur un fichier groupé, les lots portés sans en
    -- être l'ancre seraient restés annoncés « préparé » alors qu'ils sont
    -- partis.
    when not exists (
      select 1 from public.transmission_files f
      where f.batch_id = p_batch_id
         or exists (select 1 from public.transmission_file_batches fb
                    where fb.file_id = f.id and fb.batch_id = p_batch_id))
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
