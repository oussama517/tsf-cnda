-- Rollback de 20260918090000_envoi_journalisable_avant_remise.
--
-- Rétablit `record_transmission_attempt` telle que l'avait laissée
-- 20260903190000_certificat_source_unique — recopiée à l'identique ci-dessous —
-- et retire les quatre fonctions ajoutées. Aucune table ni donnée n'avait été
-- touchée : les tentatives consignées entre-temps, y compris reconstituées,
-- restent en place.
--
-- À accompagner du redéploiement de la fonction de transport d'avant — celle
-- du commit 0769c36, déployée le 18/09/2026 : la nouvelle appelle
-- check_transmission_recordable, qui aura disparu. Si seule la base revient en
-- arrière, /send refuse tout (la vérification échoue) : rien ne part, ce qui
-- est l'état sûr.

drop function if exists public.reconcile_transmission_attempt(uuid, text, jsonb, text);
drop function if exists public.check_transmission_recordable(uuid, public.transmission_transport, text, boolean);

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
  p_smtp_headers      jsonb default '{}'::jsonb,
  -- Ce sur quoi le chiffrement a reposé, au moment de cet envoi. Ces cinq
  -- valeurs ne se recalculent pas après coup : le certificat peut avoir tourné,
  -- la liste de révocation avoir été remplacée.
  p_certificate_fingerprint text default '',
  p_certificate_serial      text default '',
  p_recipient_bal           text default '',
  p_certificate_validation  text default '',
  p_revocation_source       text default ''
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
    certificate_fingerprint, certificate_serial, recipient_bal,
    certificate_validation, revocation_source,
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
    coalesce(p_certificate_fingerprint, ''), coalesce(p_certificate_serial, ''),
    coalesce(p_recipient_bal, ''), coalesce(p_certificate_validation, ''),
    coalesce(p_revocation_source, ''),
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

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb, text, text, text, text, text) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text, text, text, jsonb, text, text, text, text, text) to authenticated, service_role;

drop function if exists app.assert_accepted_attempt_recordable(uuid, uuid, text, public.transmission_transport, text, boolean);
drop function if exists app.transmission_file_of_batch(uuid, uuid);
