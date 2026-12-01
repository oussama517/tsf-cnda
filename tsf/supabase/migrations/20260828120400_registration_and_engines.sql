-- =============================================================================
-- 20260828120400_registration_and_engines
-- Inscription atomique, résolution du login court, et moteurs métier.
-- Rollback : supabase/rollback/20260828120400_registration_and_engines.sql
--
-- Convention : chaque fonction est d'abord RÉVOQUÉE de `public` et `anon`,
-- puis accordée explicitement. C'est indispensable : PostgreSQL accorde EXECUTE
-- à PUBLIC par défaut sur toute nouvelle fonction, si bien qu'un simple `grant`
-- laisserait les RPC métier appelables sans session.
--
-- Convention : les fonctions métier sont SECURITY INVOKER. Elles s'exécutent
-- donc sous la RLS de l'appelant, et ne peuvent pas servir de contournement.
-- Seules complete_registration() et email_for_username() sont SECURITY DEFINER,
-- pour des raisons documentées à leur emplacement.
--
-- Chaque fonction est précédée d'un REVOKE. PostgreSQL accorde EXECUTE à
-- PUBLIC par défaut, et Supabase place `anon` dans PUBLIC : sans ce retrait,
-- un GRANT explicite n'enlève rien et toutes les RPC restent appelables sans
-- session. Seule email_for_username() doit l'être, et c'est délibéré.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Résolution du login court.
--
-- Supabase Auth n'authentifie que par e-mail ; le prototype accepte « demo ».
-- Cette fonction fait le pont, avant le signIn, donc nécessairement sans
-- session : elle est accessible à `anon`.
--
-- RISQUE ASSUMÉ ET DOCUMENTÉ : elle expose une surface d'énumération des
-- pseudonymes (on peut tester si un pseudo existe, et obtenir l'e-mail associé).
-- C'est le prix du login court en production, décision validée. À contenir en
-- phase 3 par du rate limiting côté application, et à revoir si les pseudos
-- deviennent devinables.
-- ---------------------------------------------------------------------------
create or replace function public.email_for_username(p_username text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select u.email
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.username is not null
    and lower(p.username) = lower(btrim(p_username))
  limit 1
$$;

comment on function public.email_for_username(text) is
  'Login court -> e-mail, appelé avant signIn. Accessible sans session : surface d''énumération assumée.';

revoke all on function public.email_for_username(text) from public;
grant execute on function public.email_for_username(text) to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Inscription atomique.
--
-- Découpage en deux temps, assumé :
--   1. l'application appelle auth.signUp() — GoTrue crée l'utilisateur et hache
--      le mot de passe. Aucun code applicatif ne manipule jamais le secret ;
--   2. l'application appelle cette fonction, authentifiée. Société, profil
--      administrateur et activités sont créés dans une seule transaction : le
--      corps d'une fonction est atomique, donc une erreur métier annule tout.
--
-- Elle est SECURITY DEFINER parce qu'elle doit écrire dans `companies` avant que
-- l'appelant ait une société — aucune policy ne pourrait l'y autoriser. Elle ne
-- fait pas confiance au client pour autant : la société créée est liée à
-- auth.uid(), et aucun `company_id` n'est accepté en paramètre.
--
-- Idempotence : si un profil existe déjà, la société existante est renvoyée. Un
-- second appel après un échec réseau ne crée donc pas de doublon, et un
-- utilisateur Auth resté sans profil peut toujours terminer son inscription.
-- ---------------------------------------------------------------------------
create or replace function public.complete_registration(
  p_company_name text,
  p_siret        text,
  p_address      text,
  p_postal_code  text,
  p_city         text,
  p_first_name   text,
  p_last_name    text,
  p_phone        text                   default '',
  p_username     text                   default null,
  p_activities   public.activity_type[] default '{}'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid        uuid := auth.uid();
  v_existing   uuid;
  v_company_id uuid;
  v_siret      text;
  v_postal     text;
  v_username   text;
begin
  if v_uid is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select p.company_id into v_existing from public.profiles p where p.id = v_uid;
  if v_existing is not null then
    return v_existing;
  end if;

  -- Normalisation : le client peut envoyer « 123 456 789 00012 ».
  v_siret  := regexp_replace(coalesce(p_siret, ''), '[^0-9]', '', 'g');
  v_postal := regexp_replace(coalesce(p_postal_code, ''), '[^0-9]', '', 'g');
  v_username := nullif(lower(btrim(coalesce(p_username, ''))), '');

  if v_siret !~ '^[0-9]{14}$' then
    raise exception 'siret must contain 14 digits'
      using errcode = '22023', hint = 'invalid_siret';
  end if;
  if v_postal !~ '^[0-9]{5}$' then
    raise exception 'postal code must contain 5 digits'
      using errcode = '22023', hint = 'invalid_postal_code';
  end if;
  if length(btrim(coalesce(p_company_name, ''))) = 0
     or length(btrim(coalesce(p_address, ''))) = 0
     or length(btrim(coalesce(p_city, ''))) = 0
     or length(btrim(coalesce(p_first_name, ''))) = 0
     or length(btrim(coalesce(p_last_name, ''))) = 0 then
    raise exception 'missing required registration fields'
      using errcode = '22023', hint = 'validation_error';
  end if;
  if p_activities is null or cardinality(p_activities) = 0 then
    raise exception 'at least one activity is required'
      using errcode = '22023', hint = 'missing_activities';
  end if;

  if v_username is not null
     and exists (select 1 from public.profiles p where lower(p.username) = v_username) then
    raise exception 'username already taken'
      using errcode = '23505', hint = 'duplicate_username';
  end if;

  -- Le contrôle explicite donne un message clair ; la contrainte unique reste
  -- l'autorité en cas d'inscriptions concurrentes, d'où le bloc d'exception.
  begin
    insert into public.companies (name, siret, address, postal_code, city)
    values (btrim(p_company_name), v_siret, btrim(p_address), v_postal, btrim(p_city))
    returning id into v_company_id;
  exception
    when unique_violation then
      raise exception 'siret already registered'
        using errcode = '23505', hint = 'duplicate_siret';
  end;

  insert into public.profiles (id, company_id, username, first_name, last_name, phone, role)
  values (v_uid, v_company_id, v_username, btrim(p_first_name), btrim(p_last_name),
          btrim(coalesce(p_phone, '')), 'admin');

  insert into public.company_activities (company_id, activity)
  select v_company_id, a from unnest(p_activities) as a
  on conflict do nothing;

  return v_company_id;
end
$$;

comment on function public.complete_registration is
  'Crée société + profil admin + activités en une transaction. Le company_id est déduit de auth.uid(), jamais reçu du client.';

revoke all on function public.complete_registration from public, anon;
grant execute on function public.complete_registration to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Moteur de prescriptions.
-- L'état n'est plus stocké : il se déduit des faits. La variante à trois
-- arguments est IMMUTABLE et donc testable sur une date fixe ; la variante à
-- deux arguments applique la date du jour.
-- ---------------------------------------------------------------------------
create or replace function public.prescription_state(
  p_valid_until date,
  p_is_complete boolean,
  p_reference   date
)
returns public.prescription_state
language sql
immutable
set search_path = ''
as $$
  select case
    when not coalesce(p_is_complete, false) then 'a_completer'
    when p_valid_until is null              then 'a_completer'
    when p_valid_until < p_reference        then 'expiree'
    when p_valid_until <= p_reference + 30  then 'expire_bientot'
    else 'valide'
  end::public.prescription_state
$$;

create or replace function public.prescription_state(
  p_valid_until date,
  p_is_complete boolean
)
returns public.prescription_state
language sql
stable
set search_path = ''
as $$
  select public.prescription_state(p_valid_until, p_is_complete, current_date)
$$;

comment on function public.prescription_state(date, boolean, date) is
  'Seuil « expire bientôt » : 30 jours. Déterministe pour une date de référence donnée.';

revoke all on function public.prescription_state(date, boolean, date) from public, anon;
revoke all on function public.prescription_state(date, boolean) from public, anon;
revoke all on function public.prescription_state(date, boolean, date) from public, anon;
revoke all on function public.prescription_state(date, boolean) from public, anon;
grant execute on function public.prescription_state(date, boolean, date) to authenticated, service_role;
grant execute on function public.prescription_state(date, boolean) to authenticated, service_role;

-- Vue de confort pour la rubrique Prescriptions.
-- `security_invoker` fait appliquer la RLS de l'appelant, et non celle du
-- propriétaire de la vue : sans cela, la vue serait un contournement de la RLS.
create or replace view public.prescriptions_with_state
with (security_invoker = on) as
  select p.*,
         public.prescription_state(p.valid_until, p.is_complete) as state
  from public.prescriptions p;

revoke all on public.prescriptions_with_state from public, anon;
grant select on public.prescriptions_with_state to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Moteur du tableau de bord.
--
-- La journée métier est celle de la société, pas celle de l'appareil : le
-- prototype utilisait Calendar.current, donc le résultat changeait selon le
-- fuseau du téléphone.
--
-- « À venir » compte les missions planifiées APRÈS aujourd'hui. Le prototype
-- comptait un statut parmi les missions du jour ; la définition par date est
-- retenue, une mission de demain déjà terminée n'ayant pas à disparaître du
-- compteur. Les missions annulées sont exclues des deux compteurs.
-- ---------------------------------------------------------------------------
create or replace function public.dashboard_summary()
returns table (
  transports_today  integer,
  upcoming          integer,
  to_invoice        integer,
  rejected_invoices integer
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_tz      text;
  v_today   date;
begin
  if v_company is null then
    return;                     -- aucune session exploitable : aucune ligne
  end if;

  select c.timezone into v_tz from public.companies c where c.id = v_company;
  v_tz    := coalesce(v_tz, 'Europe/Paris');
  v_today := (now() at time zone v_tz)::date;

  return query
    select
      (select count(*)::int from public.transport_jobs j
        where j.company_id = v_company
          and j.status <> 'annule'
          and (j.scheduled_at at time zone v_tz)::date = v_today),
      (select count(*)::int from public.transport_jobs j
        where j.company_id = v_company
          and j.status <> 'annule'
          and (j.scheduled_at at time zone v_tz)::date > v_today),
      (select count(*)::int from public.invoices i
        where i.company_id = v_company and i.status = 'a_facturer'),
      (select count(*)::int from public.invoices i
        where i.company_id = v_company and i.status = 'rejetee');
end
$$;

revoke all on function public.dashboard_summary() from public, anon;
revoke all on function public.dashboard_summary() from public, anon;
grant execute on function public.dashboard_summary() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Moteur de facturation.
-- ---------------------------------------------------------------------------
create or replace function public.next_invoice_number(p_kind public.invoice_kind default 'transport')
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_prefix  text;
  v_next    integer;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  v_prefix := case when p_kind = 'libre' then 'FL-' else 'F-' end
              || to_char(now(), 'YYYY') || '-';

  select coalesce(max(substring(i.number from '[0-9]+$')::int), 0) + 1
    into v_next
  from public.invoices i
  where i.company_id = v_company
    and i.number like v_prefix || '%'
    and i.number ~ ('^' || v_prefix || '[0-9]+$');

  return v_prefix || lpad(v_next::text, 3, '0');
end
$$;

revoke all on function public.next_invoice_number(public.invoice_kind) from public, anon;
revoke all on function public.next_invoice_number(public.invoice_kind) from public, anon;
grant execute on function public.next_invoice_number(public.invoice_kind) to authenticated, service_role;

-- Transitions autorisées. Tout le reste est refusé côté serveur, quelle que
-- soit l'interface qui appelle.
create or replace function public.transition_invoice(
  p_invoice_id  uuid,
  p_new_status  public.invoice_status
)
returns public.invoices
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row     public.invoices;
  v_allowed public.invoice_status[];
begin
  -- La RLS restreint déjà ce SELECT à la société de l'appelant : une facture
  -- d'une autre société est simplement « introuvable ».
  select * into v_row from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_row.status = p_new_status then
    return v_row;               -- idempotent
  end if;

  v_allowed := case v_row.status
    when 'brouillon'  then array['a_facturer', 'annulee']
    when 'a_facturer' then array['envoyee', 'brouillon', 'annulee']
    when 'envoyee'    then array['payee', 'rejetee']
    when 'rejetee'    then array['a_facturer', 'annulee']
    else array[]::text[]        -- payee et annulee sont terminaux
  end::public.invoice_status[];

  if not (p_new_status = any (v_allowed)) then
    raise exception 'invalid invoice transition % -> %', v_row.status, p_new_status
      using errcode = '23514', hint = 'invalid_invoice_transition';
  end if;

  update public.invoices i
     set status = p_new_status
   where i.id = p_invoice_id
  returning * into v_row;

  return v_row;
end
$$;

revoke all on function public.transition_invoice(uuid, public.invoice_status) from public, anon;
revoke all on function public.transition_invoice(uuid, public.invoice_status) from public, anon;
grant execute on function public.transition_invoice(uuid, public.invoice_status) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Moteur de télétransmission (simulation).
-- Aucun envoi réel à un organisme : la fonction prépare un lot et fait évoluer
-- son état. L'interface est volontairement étroite pour qu'un connecteur
-- réglementaire réel puisse s'y substituer plus tard.
-- ---------------------------------------------------------------------------
create or replace function public.create_transmission_batch(p_invoice_ids uuid[])
returns public.transmission_batches
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_ids      uuid[];
  v_eligible integer;
  v_existing uuid;
  v_batch    public.transmission_batches;
  v_number   text;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select array_agg(distinct x order by x) into v_ids
  from unnest(coalesce(p_invoice_ids, '{}'::uuid[])) as x;

  if v_ids is null or cardinality(v_ids) = 0 then
    raise exception 'a batch needs at least one invoice'
      using errcode = '22023', hint = 'empty_batch';
  end if;

  -- Idempotence : un lot actif contenant exactement ces factures est renvoyé
  -- tel quel. Rejouer l'appel après un échec réseau ne crée pas de doublon.
  select b.id into v_existing
  from public.transmission_batches b
  where b.company_id = v_company
    and b.status <> 'rejete'
    and (select array_agg(distinct l.invoice_id order by l.invoice_id)
         from public.transmission_batch_invoices l
         where l.batch_id = b.id) = v_ids
  limit 1;

  if v_existing is not null then
    select * into v_batch from public.transmission_batches b where b.id = v_existing;
    return v_batch;
  end if;

  select count(*) into v_eligible
  from public.invoices i
  where i.id = any (v_ids)
    and i.company_id = v_company
    and i.kind = 'transport'
    and i.status = 'a_facturer';

  if v_eligible <> cardinality(v_ids) then
    raise exception 'some invoices are not eligible for transmission'
      using errcode = '23514', hint = 'invoice_not_eligible';
  end if;

  -- Contrôle explicite pour le message ; l'index partiel unique
  -- batch_invoices_single_active_batch reste l'autorité en cas de concurrence.
  if exists (
    select 1 from public.transmission_batch_invoices l
    where l.invoice_id = any (v_ids) and l.batch_status <> 'rejete'
  ) then
    raise exception 'invoice already belongs to an active batch'
      using errcode = '23505', hint = 'invoice_already_batched';
  end if;

  select 'LOT-' || to_char(now(), 'YYYY') || '-'
         || lpad((coalesce(max(substring(b.number from '[0-9]+$')::int), 0) + 1)::text, 3, '0')
    into v_number
  from public.transmission_batches b
  where b.company_id = v_company
    and b.number ~ ('^LOT-' || to_char(now(), 'YYYY') || '-[0-9]+$');

  insert into public.transmission_batches (company_id, number, status)
  values (v_company, v_number, 'prepare')
  returning * into v_batch;

  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  select v_batch.id, i.id, v_company, 'prepare'
  from public.invoices i
  where i.id = any (v_ids);

  return v_batch;
end
$$;

revoke all on function public.create_transmission_batch(uuid[]) from public, anon;
revoke all on function public.create_transmission_batch(uuid[]) from public, anon;
grant execute on function public.create_transmission_batch(uuid[]) to authenticated, service_role;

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
    return v_batch;             -- idempotent
  end if;

  v_allowed := case v_batch.status
    when 'prepare' then array['envoye']
    when 'envoye'  then array['accepte', 'rejete']
    else array[]::text[]        -- accepte et rejete sont terminaux
  end::public.batch_status[];

  if not (p_status = any (v_allowed)) then
    raise exception 'invalid batch transition % -> %', v_batch.status, p_status
      using errcode = '23514', hint = 'invalid_batch_transition';
  end if;

  update public.transmission_batches b
     set status  = p_status,
         sent_at = coalesce(b.sent_at, case when p_status = 'envoye' then now() end)
   where b.id = p_batch_id
  returning * into v_batch;

  return v_batch;
end
$$;

revoke all on function public.set_transmission_batch_status(uuid, public.batch_status) from public, anon;
revoke all on function public.set_transmission_batch_status(uuid, public.batch_status) from public, anon;
grant execute on function public.set_transmission_batch_status(uuid, public.batch_status) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Retours NOEMIE.
-- L'upsert sur (company_id, number) rend l'enregistrement idempotent : rejouer
-- un retour déjà reçu met à jour son état au lieu de créer un doublon.
-- ---------------------------------------------------------------------------
create or replace function public.register_noemie_return(
  p_number     text,
  p_status     public.noemie_status,
  p_batch_id   uuid default null,
  p_invoice_id uuid default null,
  p_label      text default ''
)
returns public.noemie_returns
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_row     public.noemie_returns;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if p_batch_id is null and p_invoice_id is null then
    raise exception 'a NOEMIE return must reference a batch or an invoice'
      using errcode = '22023', hint = 'noemie_target_required';
  end if;

  insert into public.noemie_returns (company_id, number, status, batch_id, invoice_id, label)
  values (v_company, btrim(p_number), p_status, p_batch_id, p_invoice_id, coalesce(p_label, ''))
  on conflict (company_id, number) do update
    set status     = excluded.status,
        batch_id   = excluded.batch_id,
        invoice_id = excluded.invoice_id,
        label      = excluded.label
  returning * into v_row;

  return v_row;
end
$$;

revoke all on function public.register_noemie_return(text, public.noemie_status, uuid, uuid, text)
  from public, anon;
revoke all on function public.register_noemie_return(text, public.noemie_status, uuid, uuid, text) from public, anon;
grant execute on function public.register_noemie_return(text, public.noemie_status, uuid, uuid, text)
  to authenticated, service_role;
