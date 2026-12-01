-- =============================================================================
-- Rollback de 20260831150000_transport_retries_and_mock.
--
-- La valeur « mock » de `transmission_transport` n'est PAS retirée :
-- PostgreSQL ne sait pas supprimer une valeur d'énumération, et les tentatives
-- simulées déjà journalisées perdraient leur nature — ce qui est pire que de
-- laisser une valeur inutilisée.
--
-- La fonction d'enregistrement est restituée dans sa forme à six paramètres :
-- sans clé d'idempotence et sans anti-doublon.
-- =============================================================================

drop function if exists public.mock_cnda_return(uuid, text);
drop function if exists public.mock_cnda_send(uuid, text, text);
drop function if exists public.transmission_retry_advice(uuid);

drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text);

create or replace function public.record_transmission_attempt(
  p_batch_id      uuid,
  p_transport     public.transmission_transport,
  p_status        public.transmission_attempt_status,
  p_remote_message_id text default '',
  p_error_code    text default '',
  p_error_message text default ''
)
returns public.transmissions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_file    public.transmission_files;
  v_blocking integer;
  v_next    integer;
  v_row     public.transmissions;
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

  if p_status = 'accepte' then
    select count(*) into v_blocking
    from public.b2_file_preflight(p_batch_id) where severity = 'error';
    if v_blocking > 0 then
      raise exception 'the B2 file does not pass its preflight checks'
        using errcode = '23514', hint = 'preflight_failed';
    end if;
  end if;

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, error_code, error_message, completed_at
  )
  values (
    v_company, p_batch_id, p_transport, v_next, p_status, v_file.sha256,
    coalesce(p_remote_message_id, ''), coalesce(p_error_code, ''),
    coalesce(p_error_message, ''), now()
  )
  returning * into v_row;

  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text)
  to authenticated, service_role;

drop index if exists public.transmissions_idempotency_key;
alter table public.transmissions
  drop column if exists retryable,
  drop column if exists idempotency_key;

drop table if exists public.transmission_retryable_errors;
