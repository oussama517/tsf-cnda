-- =============================================================================
-- Rollback de 20260903120000_gie_campaign_prerequisites.
--
-- Retire la place faite pour la campagne : l'identifiant de chiffrement,
-- l'annuaire, les magasins de certificats et de listes de révocation, les six
-- vérifications déclarées, et la garde qui refusait un envoi réel sans
-- identifiant attribué.
--
-- Rien de ce qui disparaît ici ne contenait de donnée : les magasins sont vides
-- par construction, et l'identifiant n'a pas encore été attribué par le GIE.
-- =============================================================================

drop function if exists public.gie_campaign_readiness();
drop table if exists public.certificate_check_rules;
drop table if exists public.gie_revocation_lists;
drop table if exists public.gie_certificates;
drop table if exists public.gie_directory_endpoints;

alter table public.companies
  drop constraint if exists companies_gie_encryption_software_id;
alter table public.companies
  drop column if exists gie_encryption_software_id;

-- Le journal retrouve sa version sans la garde sur l'identifiant.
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
