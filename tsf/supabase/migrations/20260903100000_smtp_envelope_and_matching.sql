-- =============================================================================
-- 20260903100000_smtp_envelope_and_matching
-- L'enveloppe SMTP se compose, se mémorise, et sert de clé de rapprochement.
-- Rollback : supabase/rollback/20260903100000_smtp_envelope_and_matching.sql
--
-- CE QUE LE SUJET EST VRAIMENT
--
-- Nous le traitions comme un libellé, avec un gabarit libre dont le défaut
-- valait le nom du fichier. ETS-DT-001 v01.52.00 § 4.1.6.1 et son annexe A3-1
-- en font tout autre chose : un identifiant structuré, et LA clé de
-- rapprochement de toute la chaîne retour.
--
--     IR/exercice/compostage/nnnnn
--
--   * « IR » annonce un flux IRIS/B2 émis par un « autres PS ». Le champ
--     « vvvvvv » des cliniques et établissements N'EXISTE PAS pour ce profil ;
--   * « exercice » est le numéro émetteur, identique au champ émetteur du
--     type 000, et donc numérique ;
--   * « compostage » identifie de façon unique chaque message d'un émetteur,
--     au format AAAAMMJJHHMMSSxxxxx, et « doit être différent des messages
--     SMTP précédents » ;
--   * « nnnnn » est le nombre de factures du fichier, cadré à droite, égal à
--     celui du fichier logique.
--
-- POURQUOI CELA COMPTE PLUS QUE LA FORME
--
-- Il n'y a pas d'ARL pour les « autres PS » — ETS-DT-001 § 3.1, ETS-DT-003 § 4
-- et VALID-PTV-001 figure 4 le disent chacun de leur côté. Nos seules preuves
-- d'acheminement sont donc l'avis de remise et l'avis de non-remise, et § 3.3
-- précise que l'avis « contient le champ sujet du message SMTP concerné ».
-- Le frontal, lui, renvoie ce même sujet dans l'en-tête « In-Reply-To ».
--
-- Un sujet mal formé ne fait pas échouer l'envoi. Il rend tous les retours
-- orphelins, ce qui se découvre des semaines plus tard.
--
-- D'où les trois volets de cette migration : composer le sujet, mémoriser
-- l'enveloppe émise (§ 3.3 : « mémoriser l'en-tête du message SMTP et le
-- fichier joint »), et rapprocher par « In-Reply-To » plutôt que par une
-- heuristique sur le nom de fichier.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Le compostage.
--
-- Quatorze chiffres d'horodatage à la seconde, puis cinq chiffres qui
-- distinguent deux messages d'une même seconde. L'unicité n'est pas laissée à
-- l'espoir : un index l'impose par société, et `clock_timestamp()` est employé
-- plutôt que `now()` pour que deux appels d'une même transaction diffèrent.
-- ---------------------------------------------------------------------------
create or replace function app.new_compostage()
returns text
language sql
volatile
set search_path = ''
as $$
  select to_char(clock_timestamp() at time zone 'UTC', 'YYYYMMDDHH24MISS')
      || lpad((floor(random() * 100000))::int::text, 5, '0');
$$;

comment on function app.new_compostage() is
  'Compostage du sujet SMTP, ETS-DT-001 § 4.1.6.1 : AAAAMMJJHHMMSSxxxxx. Dix-neuf chiffres. L''unicité effective est garantie par l''index sur transmissions, pas par cette fonction seule.';

-- ---------------------------------------------------------------------------
-- L'enveloppe complète, calculée depuis le fichier lui-même.
--
-- Elle n'est pas stockée : elle se recalcule, sauf le compostage qui est tiré à
-- chaque appel. L'appelant fait donc : calculer, envoyer, journaliser ce qu'il
-- a envoyé.
-- ---------------------------------------------------------------------------
create or replace function public.b2_smtp_envelope(p_batch_id uuid)
returns table (
  subject             text,
  compostage          text,
  exercice            text,
  invoice_count       integer,
  content_description text,
  recipient_address   text,
  is_test             boolean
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
    v_company.b2_test_mode;
end
$$;

comment on function public.b2_smtp_envelope(uuid) is
  'Enveloppe SMTP d''un lot : sujet au profil « autres PS », description de contenu, adresse AMO dérivée du fichier. Un compostage neuf est tiré à chaque appel — l''appelant journalise ensuite ce qu''il a réellement envoyé.';

revoke all on function public.b2_smtp_envelope(uuid) from public, anon;
grant execute on function public.b2_smtp_envelope(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Mémorisation de l'enveloppe émise — ETS-DT-001 § 3.3.
--
-- Le fichier joint était déjà conservé, immuable, dans `transmission_files`.
-- L'en-tête ne l'était pas : nous ne gardions que l'empreinte du contenu et la
-- réponse 250 du serveur, tronquée. Il manquait précisément ce que citent les
-- retours.
-- ---------------------------------------------------------------------------
alter table public.transmissions
  add column if not exists compostage      text  not null default '',
  add column if not exists smtp_subject    text  not null default '',
  add column if not exists smtp_message_id text  not null default '',
  add column if not exists smtp_headers    jsonb not null default '{}'::jsonb;

-- « Le champ compostage doit être différent des messages SMTP précédents. »
create unique index if not exists transmissions_compostage_unique
  on public.transmissions (company_id, compostage)
  where compostage <> '';

-- Le rapprochement se fait par le sujet : il doit se retrouver vite.
create index if not exists transmissions_smtp_subject_idx
  on public.transmissions (company_id, smtp_subject)
  where smtp_subject <> '';

comment on column public.transmissions.smtp_subject is
  'Sujet réellement émis. C''est la clé de rapprochement : les avis de non-remise le citent, et le frontal le renvoie en In-Reply-To (ETS-DT-001 § 3.3 et § 4.1.1).';
comment on column public.transmissions.smtp_headers is
  'En-tête SMTP complet du message émis, mémorisé au titre d''ETS-DT-001 § 3.3. Sans secret : le mot de passe de la boîte n''y figure jamais.';
comment on column public.transmissions.compostage is
  'Troisième segment du sujet. Unique par société, index transmissions_compostage_unique.';

-- ---------------------------------------------------------------------------
-- Le journal accepte désormais l'enveloppe.
--
-- Le sujet est CONTRÔLÉ, pas cru sur parole : une tentative acceptée dont le
-- sujet ne suit pas le profil « autres PS » serait une tentative dont aucun
-- retour ne se rattacherait. Autant la refuser tout de suite.
-- ---------------------------------------------------------------------------
-- L'ancienne signature à sept arguments doit disparaître : conservée, elle
-- rendrait ambigu tout appel qui s'arrête avant les paramètres d'enveloppe.
drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status,
  text, text, text, text);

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

comment on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb) is
  'Consigne une tentative d''envoi et l''enveloppe SMTP émise (ETS-DT-001 § 3.3). Idempotente par clé d''appelant. `accepte` signifie que le transport a pris le message, jamais que l''Assurance Maladie a accepté les factures.';

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Côté retour : ce que le message cite, et ce qu'il portait.
-- ---------------------------------------------------------------------------
alter table public.return_files
  add column if not exists in_reply_to  text  not null default '',
  add column if not exists smtp_headers jsonb not null default '{}'::jsonb;

create index if not exists return_files_in_reply_to_idx
  on public.return_files (company_id, in_reply_to)
  where in_reply_to <> '';

comment on column public.return_files.in_reply_to is
  'Sujet du message aller, tel que le frontal le renvoie (ETS-DT-001 § 4.1.1). C''est par lui que le rattachement se fait, l''heuristique sur le nom de fichier ne servant plus que de recours.';

-- ---------------------------------------------------------------------------
-- Classement v3 : le rapprochement documenté passe avant l'heuristique.
-- ---------------------------------------------------------------------------
drop function if exists public.classify_return_file(text, text);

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

comment on function public.classify_return_file(text, text, text) is
  'Classe un retour et le rattache à son lot. Le rapprochement par In-Reply-To (ETS-DT-001 § 3.3) prime ; l''identification de fichier ne sert que de recours, et le rationale dit toujours par quelle voie le rattachement a été obtenu.';

revoke all on function public.classify_return_file(text, text, text) from public, anon;
grant execute on function public.classify_return_file(text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Import v3 : le brut, l'en-tête, et le rattachement.
-- ---------------------------------------------------------------------------
drop function if exists public.import_return_file(text, text, public.return_file_kind, text);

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

comment on function public.import_return_file(text, text, public.return_file_kind, text, text, jsonb) is
  'Enregistre un retour tel qu''il a été reçu, en-tête compris, et le rattache à son lot. Idempotente par empreinte du contenu. Le brut est conservé avant toute tentative d''analyse.';

revoke all on function public.import_return_file(text, text, public.return_file_kind, text, text, jsonb) from public, anon;
grant execute on function public.import_return_file(text, text, public.return_file_kind, text, text, jsonb) to authenticated, service_role;
