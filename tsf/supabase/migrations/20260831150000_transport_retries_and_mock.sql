-- =============================================================================
-- 20260831150000_transport_retries_and_mock
-- Le transport simulé, l'idempotence des envois et la reprise sur échec.
-- Rollback : supabase/rollback/20260831150000_transport_retries_and_mock.sql
--
-- POURQUOI UN TRANSPORT SIMULÉ EN BASE, ET NON SEULEMENT EN TYPESCRIPT
--
-- Le cycle complet — fichier, envoi, retour, classement, rattachement, statut —
-- doit pouvoir être éprouvé AVANT d'avoir l'accès GIE. Écrit en TypeScript, il
-- ne le serait pas : la fonction Edge ne s'exécute pas ici, et un mock qu'on ne
-- lance jamais ne prouve rien.
--
-- Le simulateur vit donc là où les tests tournent. Le `MockCndaTransport` de la
-- fonction Edge s'appuie sur les mêmes fonctions : les deux racontent la même
-- histoire, mais celle-ci est vérifiée.
--
-- UN ENVOI SIMULÉ NE DOIT JAMAIS RESSEMBLER À UN VRAI
--
-- D'où une valeur d'énumération distincte plutôt qu'un drapeau : le dossier de
-- conformité ne doit pas pouvoir présenter une transmission simulée comme une
-- transmission réelle, fût-ce par inattention.
-- =============================================================================

do $$
begin
  if not exists (
    select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
    where t.typname = 'transmission_transport' and e.enumlabel = 'mock'
  ) then
    alter type public.transmission_transport add value 'mock';
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- IDEMPOTENCE ET REPRISE
--
-- Deux besoins voisins qu'il ne faut pas confondre :
--
--   * L'IDEMPOTENCE protège du rejeu. Un appel réseau qui échoue APRÈS que le
--     serveur a pris le message se rejoue naturellement ; sans clé, il
--     enregistrerait deux tentatives pour un seul envoi.
--   * L'ANTI-DOUBLON protège le Frontal. Transmettre deux fois le même contenu
--     lui fait recevoir deux fois le même lot, ce que le CNDA compte comme une
--     anomalie — et le rang de lot ne peut pas resservir avant 160 jours.
--
-- Le premier se règle par une clé fournie par l'appelant ; le second par
-- l'empreinte du fichier, que l'appelant ne choisit pas.
-- ---------------------------------------------------------------------------
alter table public.transmissions
  add column if not exists idempotency_key text not null default '',
  add column if not exists retryable boolean not null default false;

create unique index if not exists transmissions_idempotency_key
  on public.transmissions (batch_id, idempotency_key)
  where idempotency_key <> '';

comment on column public.transmissions.idempotency_key is
  'Clé fournie par l''appelant pour rejouer un envoi sans le dupliquer. Vide quand l''appelant n''en fournit pas : l''anti-doublon par empreinte reste, lui, toujours actif.';
comment on column public.transmissions.retryable is
  'La cause de l''échec autorise-t-elle une nouvelle tentative. Faux par défaut : on ne relance pas le Frontal sur une erreur qu''on ne comprend pas.';

-- ---------------------------------------------------------------------------
-- QUELLES ERREURS SE REJOUENT
--
-- La liste est COURTE et FERMÉE, et le défaut est « non ». Relancer sur une
-- erreur inconnue, c'est marteler le serveur du CNDA avec un fichier qu'il
-- refuse — le meilleur moyen de transformer une anomalie en incident.
--
-- Les codes ci-dessous sont ceux que produit la couche de transport de ce
-- dépôt. Le jour où l'ETS-DT-001 en vigueur nommera les siens, cette table
-- s'étend sans toucher au reste.
-- ---------------------------------------------------------------------------
create table if not exists public.transmission_retryable_errors (
  error_code text primary key,
  reason     text not null,
  -- Délai conseillé avant la tentative suivante.
  wait_minutes integer not null default 15 check (wait_minutes >= 0)
);

comment on table public.transmission_retryable_errors is
  'Codes d''erreur de transport qui autorisent une nouvelle tentative. Liste fermée : tout ce qui n''y figure pas ne se rejoue pas automatiquement.';

alter table public.transmission_retryable_errors enable row level security;
revoke all on public.transmission_retryable_errors from public, anon, authenticated;
grant select on public.transmission_retryable_errors to authenticated;
grant all on public.transmission_retryable_errors to service_role;

drop policy if exists transmission_retryable_errors_read on public.transmission_retryable_errors;
create policy transmission_retryable_errors_read on public.transmission_retryable_errors
  for select to authenticated using (true);

insert into public.transmission_retryable_errors (error_code, reason, wait_minutes) values
  ('RESEAU',        'Coupure réseau ou hôte injoignable : le fichier n''est pas parti.', 5),
  ('TIMEOUT',       'Le serveur n''a pas répondu dans le délai imparti.', 10),
  ('SMTP_4XX',      'Refus temporaire du serveur SMTP (classe 4xx) : réessayer plus tard.', 15),
  ('BAL_INDISPONIBLE', 'La boîte aux lettres de l''émetteur n''a pas répondu.', 15)
on conflict (error_code) do update
  set reason = excluded.reason, wait_minutes = excluded.wait_minutes;

-- ---------------------------------------------------------------------------
-- L'enregistrement d'une tentative, avec ses deux protections.
--
-- La signature gagne une clé d'idempotence : `create or replace` ne sait pas
-- changer le nombre de paramètres, d'où la suppression préalable.
-- ---------------------------------------------------------------------------
drop function if exists public.record_transmission_attempt(
  uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text);

-- `create or replace` et non `create` : la migration doit pouvoir se rejouer.
-- Un `create` échouerait au second passage sur « function already exists with
-- same argument types », alors que la forme à six paramètres, elle, a bien
-- disparu.
create or replace function public.record_transmission_attempt(
  p_batch_id          uuid,
  p_transport         public.transmission_transport,
  p_status            public.transmission_attempt_status,
  p_remote_message_id text default '',
  p_error_code        text default '',
  p_error_message     text default '',
  p_idempotency_key   text default ''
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
  end if;

  select coalesce(max(t.attempt_number), 0) + 1 into v_next
  from public.transmissions t where t.batch_id = p_batch_id;

  insert into public.transmissions (
    company_id, batch_id, transport, attempt_number, status, content_sha256,
    remote_message_id, error_code, error_message, idempotency_key, retryable,
    completed_at
  )
  values (
    v_company, p_batch_id, p_transport, v_next, p_status, v_file.sha256,
    coalesce(p_remote_message_id, ''), coalesce(p_error_code, ''),
    coalesce(p_error_message, ''), v_key,
    -- Le défaut est « non » : on ne relance pas sur une erreur qu'on ne
    -- comprend pas.
    p_status <> 'accepte' and exists (
      select 1 from public.transmission_retryable_errors e
      where e.error_code = coalesce(p_error_code, '')),
    now()
  )
  returning * into v_row;

  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

comment on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text) is
  'Enregistre une tentative d''envoi. Idempotente par clé d''appelant ; refuse de transmettre deux fois le même fichier ; rejoue le contrôle avant envoi avant toute acceptation.';

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Faut-il réessayer, et quand.
--
-- La question se pose après chaque échec, et la réponse ne doit pas dépendre de
-- qui la pose : le worker, l'écran et l'opérateur lisent la même.
-- ---------------------------------------------------------------------------
create or replace function public.transmission_retry_advice(p_batch_id uuid)
returns table (
  should_retry  boolean,
  reason        text,
  attempts      integer,
  last_error    text,
  retry_after   timestamptz
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_last public.transmissions;
  v_wait integer;
  v_max  constant integer := 5;
begin
  select * into v_last from public.transmissions t
  where t.batch_id = p_batch_id order by t.attempt_number desc limit 1;

  if not found then
    return query select false, 'Aucune tentative : le lot n''a pas encore été remis au transport.',
                        0, '', null::timestamptz;
    return;
  end if;

  if v_last.status = 'accepte' then
    return query select false, 'Le transport a pris le message : il n''y a rien à réessayer.',
                        v_last.attempt_number, '', null::timestamptz;
    return;
  end if;

  if not v_last.retryable then
    return query select false,
      format('L''erreur « %s » ne se rejoue pas : elle demande une correction, pas une relance.',
             coalesce(nullif(v_last.error_code, ''), 'inconnue')),
      v_last.attempt_number, v_last.error_message, null::timestamptz;
    return;
  end if;

  -- Une erreur rejouable ne l'est pas indéfiniment. Au-delà, c'est que la cause
  -- n'était pas passagère.
  if v_last.attempt_number >= v_max then
    return query select false,
      format('%s tentatives ont échoué : la cause n''est pas passagère.', v_last.attempt_number),
      v_last.attempt_number, v_last.error_message, null::timestamptz;
    return;
  end if;

  select e.wait_minutes into v_wait from public.transmission_retryable_errors e
  where e.error_code = v_last.error_code;

  return query select true,
    format('Erreur passagère « %s » : une nouvelle tentative est possible.', v_last.error_code),
    v_last.attempt_number, v_last.error_message,
    v_last.completed_at + make_interval(mins => coalesce(v_wait, 15));
end
$$;

comment on function public.transmission_retry_advice(uuid) is
  'Faut-il réessayer l''envoi d''un lot, pourquoi, et à partir de quand. Cinq tentatives au plus ; une erreur non listée comme passagère ne se rejoue jamais.';

revoke all on function public.transmission_retry_advice(uuid) from public, anon;
grant execute on function public.transmission_retry_advice(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- LE TRANSPORT SIMULÉ
--
-- Il ne contourne rien. Il appelle les MÊMES fonctions que le transport réel —
-- contrôle avant envoi, journal, import de retour, classement, rattachement,
-- statut — et se contente de fabriquer ce que le réseau apporterait.
--
-- C'est ce qui rend le cycle éprouvable sans le GIE, et c'est aussi ce qui fait
-- que le jour où le GIE répond, il n'y aura rien à réécrire : seule la couche
-- qui parle au réseau change.
--
-- TODO_GIE_VALIDATION — Le CONTENU des retours simulés est vraisemblable, pas
-- officiel. Un message de service et un RSP réels ont une structure que
-- l'ETS-DT-003 décrit et que nous n'avons pas. Ce que ces simulations
-- éprouvent, c'est le CYCLE — rattachement, idempotence, statuts — jamais la
-- forme exacte des fichiers.
-- ---------------------------------------------------------------------------
create or replace function public.mock_cnda_send(
  p_batch_id uuid,
  p_scenario text default 'succes',
  p_idempotency_key text default ''
)
returns public.transmissions
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if p_scenario = 'succes' then
    return public.record_transmission_attempt(
      p_batch_id, 'mock', 'accepte',
      'mock-' || substr(md5(p_batch_id::text || clock_timestamp()::text), 1, 12),
      '', '', p_idempotency_key);

  elsif p_scenario = 'erreur_reseau' then
    -- Erreur PASSAGÈRE : `transmission_retry_advice()` autorisera une reprise.
    return public.record_transmission_attempt(
      p_batch_id, 'mock', 'erreur', '', 'RESEAU',
      'Hôte du Réseau SESAM-Vitale injoignable (simulation).', p_idempotency_key);

  elsif p_scenario = 'refus_definitif' then
    -- Erreur DÉFINITIVE : elle demande une correction, pas une relance.
    return public.record_transmission_attempt(
      p_batch_id, 'mock', 'refuse', '', 'ENCAPSULATION_NON_CONFIRMEE',
      'Règles d''encapsulation non communiquées par le CNDA (simulation).', p_idempotency_key);
  end if;

  raise exception 'unknown mock send scenario %', p_scenario
    using errcode = '22023', hint = 'unknown_mock_scenario';
end
$$;

comment on function public.mock_cnda_send(uuid, text, text) is
  'Envoi simulé : succes, erreur_reseau (rejouable) ou refus_definitif. Passe par record_transmission_attempt(), donc par le contrôle avant envoi et le journal.';

revoke all on function public.mock_cnda_send(uuid, text, text) from public, anon;
grant execute on function public.mock_cnda_send(uuid, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le retour simulé.
--
-- Son en-tête RECOPIE le premier enregistrement du fichier transmis : c'est
-- ainsi qu'un vrai retour se rattache à son lot, par l'identification de
-- fichier du type 000. La simulation emprunte le même chemin plutôt que de
-- poser le rattachement à la main — sinon elle n'éprouverait rien.
-- ---------------------------------------------------------------------------
create or replace function public.mock_cnda_return(
  p_batch_id uuid,
  p_scenario text default 'paiement_531'
)
returns public.return_files
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_file    public.transmission_files;
  v_entete  text;
  v_nom     text;
  v_corps   text;
begin
  select * into v_file from public.transmission_files f where f.batch_id = p_batch_id;
  if not found then
    raise exception 'no B2 file has been produced for this batch'
      using errcode = 'P0002', hint = 'b2_file_missing';
  end if;
  v_entete := split_part(v_file.content, E'\n', 1);

  if p_scenario = 'message_service' then
    v_nom   := 'MESSAGE-SERVICE-2111.txt';
    v_corps := 'MESSAGE DE SERVICE 2111 — REJET GLOBAL DU FICHIER (simulation).';
  elsif p_scenario = 'paiement_531' then
    v_nom   := 'NOEMIE-531.txt';
    v_corps := 'RSP NOEMIE 531 — PAIEMENT DES PRESTATIONS LIQUIDEES (simulation).';
  elsif p_scenario = 'rejet_900' then
    v_nom   := 'NOEMIE-900.txt';
    v_corps := 'RSP NOEMIE 900 — REJET OU SIGNALEMENT (simulation).';
  elsif p_scenario = 'inconnu' then
    -- En-tête B2 lisible, donc rattachable au lot, mais aucune référence dans
    -- le nom : le classement doit rendre « inconnu » plutôt que de deviner.
    v_nom   := 'retour-sans-reference.txt';
    v_corps := 'RETOUR NON IDENTIFIE (simulation).';
  elsif p_scenario = 'malforme' then
    -- Ni en-tête B2, ni référence : ni classement, ni rattachement. Le brut est
    -- conservé quand même — c'est tout l'intérêt.
    return public.import_return_file(
      'retour-illisible.bin',
      'contenu illisible ' || substr(md5(p_batch_id::text), 1, 16));
  else
    raise exception 'unknown mock return scenario %', p_scenario
      using errcode = '22023', hint = 'unknown_mock_scenario';
  end if;

  return public.import_return_file(v_nom, v_entete || E'\n' || v_corps);
end
$$;

comment on function public.mock_cnda_return(uuid, text) is
  'Retour simulé : message_service, paiement_531, rejet_900, inconnu ou malforme. Son en-tête recopie celui du fichier transmis, de sorte que le rattachement au lot emprunte le vrai chemin. TODO_GIE_VALIDATION : le contenu est vraisemblable, pas officiel.';

revoke all on function public.mock_cnda_return(uuid, text) from public, anon;
grant execute on function public.mock_cnda_return(uuid, text) to authenticated, service_role;
