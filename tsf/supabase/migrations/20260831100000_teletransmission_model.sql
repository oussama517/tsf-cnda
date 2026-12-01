-- =============================================================================
-- 20260831100000_teletransmission_model
-- Le modèle de la télétransmission directe : classification, rattachement,
-- statuts dérivés, et la vue que réclame la spécification.
-- Rollback : supabase/rollback/20260831100000_teletransmission_model.sql
--
-- CE QUI EST ICI, ET CE QUI EST DANS LA FONCTION EDGE
--
-- La demande décrit un `TeletransmissionService` complet : envoi SMTP, relève
-- POP3, stockage brut, classification, rattachement, statuts. Ces
-- responsabilités ne vivent pas au même endroit, et c'est délibéré :
--
--   * TOUT CE QUI SE RAISONNE vit ici, en SQL — classification, rattachement,
--     idempotence, statuts. C'est du code qu'on peut éprouver aujourd'hui, sans
--     réseau et sans les paramètres CNDA.
--   * TOUT CE QUI PARLE AU RÉSEAU vit dans `supabase/functions/teletransmission`
--     — clients SMTP et POP3, configuration. C'est du code qu'on ne peut PAS
--     éprouver tant que les paramètres officiels manquent.
--
-- Cette frontière maximise la surface vérifiée. Le jour où les paramètres
-- arrivent, ce qui reste à valider est un tuyau, pas une logique.
--
-- CE QUI N'EST PAS DEVINÉ
--
-- La documentation ETS-DT-003, qui décrit le contenu des retours NOEMIE, ne
-- figure pas au dossier. Aucune position de champ NOEMIE n'est donc écrite
-- nulle part. La classification ci-dessous ne s'appuie que sur des signaux
-- documentés — la structure B2 de l'en-tête, l'identification de fichier — et
-- rend « inconnu » plutôt qu'une hypothèse quand elle ne sait pas.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. UN RETOUR PEUT ÊTRE DE NATURE INCONNUE, ET DOIT POUVOIR LE DIRE
--
-- L'énumération ne connaissait que le message de service et le RSP. Un fichier
-- qu'on ne sait pas classer devait donc être rangé dans l'une des deux cases,
-- ce qui revenait à inventer. « inconnu » est la seule réponse honnête quand la
-- documentation manque — et elle reste exploitable : le brut est conservé, et
-- le classement pourra être repris.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_enum e
    join pg_type t on t.oid = e.enumtypid
    where t.typname = 'return_file_kind' and e.enumlabel = 'inconnu'
  ) then
    alter type public.return_file_kind add value 'inconnu';
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- 2. CE QUE L'ON SAIT D'UN RETOUR, ET CE QU'ON N'EN SAIT PAS
--
-- Le contenu brut était déjà conservé. Manquaient trois choses que la
-- spécification réclame : savoir si le retour a pu être analysé, pourquoi il ne
-- l'a pas été, et à quelle facture il se rapporte.
--
-- `parsed` vaut faux par défaut, et le restera tant qu'ETS-DT-003 manquera.
-- C'est le point important : un retour non analysé n'est pas un retour perdu.
-- Son brut est là, son rattachement au lot aussi, et le test technique du
-- cahier ne demande rien de plus.
-- ---------------------------------------------------------------------------
alter table public.return_files
  add column if not exists parsed              boolean not null default false,
  add column if not exists parse_error_code    text    not null default '',
  add column if not exists parse_error_message text    not null default '',
  add column if not exists invoice_id          uuid;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'return_files_invoice_fk') then
    alter table public.return_files
      add constraint return_files_invoice_fk
      foreign key (invoice_id, company_id)
      references public.invoices (id, company_id) on delete set null;
  end if;
end
$$;

-- L'HEURE DE RELÈVE EST CELLE DE L'HORLOGE, PAS CELLE DE LA TRANSACTION.
--
-- `now()` rend l'instant de DÉBUT de transaction : une relève qui importe vingt
-- messages d'un coup les horodate tous à la même microseconde. « Le dernier
-- retour reçu » devient alors indéterminé, et le statut du lot avec lui — un
-- message de service et un RSP arrivés ensemble donnaient l'un ou l'autre selon
-- l'humeur du planificateur. `clock_timestamp()` avance à chaque appel et rend
-- l'ordre de relève fidèle.
alter table public.return_files
  alter column received_at set default clock_timestamp();

comment on column public.return_files.received_at is
  'Instant de relève, pris à l''horloge et non au début de la transaction : une relève groupée doit garder l''ordre d''arrivée.';

comment on column public.return_files.parsed is
  'Le contenu a pu être analysé champ par champ. Faux tant que la documentation ETS-DT-003 manque : le brut suffit alors au dossier.';
comment on column public.return_files.invoice_id is
  'Facture concernée, quand le lot n''en porte qu''une — ce qui est la règle en recette CNDA : une facture, un lot, un fichier.';

-- Les nouvelles colonnes rejoignent celles que la prise en compte peut écrire.
-- Le reste du fichier retour demeure un constat immuable.
create or replace function app.forbid_return_file_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_writable constant text[] := array[
    'acknowledged_at', 'parsed', 'parse_error_code', 'parse_error_message', 'invoice_id'
  ];
begin
  if tg_op = 'DELETE' then
    raise exception 'a return file cannot be deleted'
      using errcode = '23514', hint = 'return_file_frozen';
  end if;
  if (to_jsonb(old) - v_writable) is distinct from (to_jsonb(new) - v_writable) then
    raise exception 'a return file is read-only except for its acknowledgement and its parsing'
      using errcode = '23514', hint = 'return_file_frozen';
  end if;
  return new;
end
$$;

grant update (acknowledged_at, parsed, parse_error_code, parse_error_message, invoice_id)
  on public.return_files to authenticated;

-- ---------------------------------------------------------------------------
-- 3. LA CLASSIFICATION, ET SES LIMITES ASSUMÉES
--
-- Le volet technique distingue deux catégories de retours, mais ne donne AUCUN
-- marqueur permettant de les reconnaître dans le contenu. Sans ETS-DT-003, une
-- classification par le contenu serait une invention.
--
-- Cette fonction ne s'appuie donc que sur ce qui est documenté ou observable
-- sans risque :
--
--   * la STRUCTURE B2 de l'en-tête — 128 caractères, identification de fichier
--     lisible en positions 50-55 — qui rattache le retour à un lot émis ;
--   * le NOM DU FICHIER, dont la boîte aux lettres nomme la référence. C'est
--     une HEURISTIQUE, et elle est annoncée comme telle par `confidence`.
--
-- Elle rend une PROPOSITION. `import_return_file()` ne la retient que si
-- l'appelant n'a rien affirmé : une classification devinée ne doit jamais
-- écraser une classification connue.
-- ---------------------------------------------------------------------------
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
  v_company uuid := app.current_company_id();
  v_head    text;
  v_ident   text;
  v_ref     text;
  v_batch   uuid;
  v_b2      boolean := false;
begin
  v_head := split_part(coalesce(p_content, ''), E'\n', 1);
  v_b2   := length(v_head) = 128;

  -- Identification de fichier, type 000 positions 50-55. C'est le seul lien que
  -- le format garantisse entre un retour et le lot auquel il répond.
  if v_b2 then
    v_ident := btrim(substring(v_head from 50 for 6));
    if v_ident ~ '^[0-9]+$' then
      select b.id into v_batch
      from public.transmission_batches b
      where b.company_id = v_company
        and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
        and substring(b.number from '[0-9]+$')::bigint = v_ident::bigint
      order by b.created_at desc
      limit 1;
    end if;
  end if;

  -- Référence lue dans le NOM du fichier. Heuristique : la boîte aux lettres
  -- nomme ses retours, mais aucun document du dossier ne fixe ce nommage.
  v_ref := (regexp_match(coalesce(p_filename, ''), '(?:^|[^0-9])(2111|531|900)(?:[^0-9]|$)'))[1];

  return query select
    case
      when v_ref = '2111'        then 'message_service'::public.return_file_kind
      when v_ref in ('531','900') then 'rsp'::public.return_file_kind
      else 'inconnu'::public.return_file_kind
    end,
    coalesce(v_ref, ''),
    v_batch,
    case
      when v_ref is not null and v_batch is not null then 'nom de fichier et rattachement au lot'
      when v_ref is not null                          then 'nom de fichier seul'
      when v_batch is not null                        then 'rattachement au lot seul'
      else 'aucun signal exploitable'
    end,
    case
      when not v_b2 then
        'Le contenu ne commence pas par un enregistrement de 128 caractères : il n''a pas la forme d''un fichier B2.'
      when v_batch is null then
        format('En-tête B2 lisible, identification « %s », mais aucun lot émis ne porte ce rang.',
               coalesce(v_ident, ''))
      else
        format('En-tête B2 lisible, identification « %s », rattachée au lot émis correspondant.', v_ident)
    end;
end
$$;

comment on function public.classify_return_file(text, text) is
  'Proposition de classement d''un fichier retour. Ne s''appuie que sur la structure B2 de l''en-tête et sur le nom du fichier — heuristique annoncée. Rend « inconnu » plutôt qu''une hypothèse : la documentation ETS-DT-003 manque au dossier.';

revoke all on function public.classify_return_file(text, text) from public, anon;
grant execute on function public.classify_return_file(text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. LE STATUT SE DÉDUIT DES FAITS
--
-- La spécification demande de distinguer l'état du transport de l'état du
-- traitement Assurance Maladie, et de ne pas se contenter d'un booléen.
--
-- Le statut n'est donc STOCKÉ NULLE PART : il se calcule à partir de faits qui,
-- eux, sont immuables — une tentative d'envoi, un fichier retour. Un statut
-- stocké se désynchronise ; un statut calculé ne peut pas mentir.
--
-- POURQUOI « rejet_ou_signalement » ET NON DEUX STATUTS
--
-- Le volet technique range sous la même référence 900 les « rejets ou
-- signalements éventuels de certaines prestations ». Les distinguer suppose de
-- lire le contenu du RSP, donc ETS-DT-003, qui manque. Deux statuts dont un
-- serait attribué au hasard vaudraient moins qu'un seul, honnête.
-- ---------------------------------------------------------------------------
create or replace function app.batch_teletransmission_status(p_batch_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
  with derniere_tentative as (
    select t.status from public.transmissions t
    where t.batch_id = p_batch_id
    order by t.attempt_number desc limit 1
  ),
  dernier_retour as (
    select r.kind, r.reference from public.return_files r
    where r.batch_id = p_batch_id
    order by r.received_at desc, r.created_at desc, r.id desc limit 1
  )
  select case
    when (select count(*) from public.transmission_files f where f.batch_id = p_batch_id) = 0
      then 'prepare'
    when not exists (select 1 from derniere_tentative)
      then 'fichier_produit'
    when (select status from derniere_tentative) <> 'accepte'
      then 'erreur_transport'
    when (select kind from dernier_retour) = 'message_service'
      then 'message_de_service'
    when (select reference from dernier_retour) = '531'
      then 'paye'
    when (select reference from dernier_retour) = '900'
      then 'rejet_ou_signalement'
    when exists (select 1 from dernier_retour)
      then 'retour_a_classer'
    else 'attente_rsp'
  end;
$$;

comment on function app.batch_teletransmission_status(uuid) is
  'Statut d''un lot, déduit des tentatives d''envoi et des retours reçus, jamais stocké. « rejet_ou_signalement » couvre la référence 900, que le volet technique ne sépare pas et qu''ETS-DT-003 seul permettrait de trancher.';

-- ---------------------------------------------------------------------------
-- 5. LA VUE DE LA SPÉCIFICATION
--
-- Une ligne par facture transmise, portant ce que la demande énumère :
-- facture, numéro de lot, nom du fichier B2, date d'envoi, statut, identifiant
-- rendu par le transport.
--
-- C'est une VUE et non une table : les mêmes faits, lus autrement. Les
-- dupliquer dans une table de plus créerait un second endroit où la vérité
-- pourrait diverger.
-- ---------------------------------------------------------------------------
create or replace view public.teletransmissions
with (security_invoker = true)
as
  select
    b.id                as batch_id,
    b.company_id,
    i.id                as invoice_id,
    i.number            as invoice_number,
    b.number            as lot_number,
    f.filename          as b2_filename,
    f.sha256            as b2_sha256,
    btrim(substring(split_part(f.content, E'\n', 1) from 50 for 6)) as b2_file_id,
    b.prepared_at,
    b.sent_at,
    t.transport,
    t.attempt_number,
    t.remote_message_id as smtp_message_id,
    t.error_code,
    t.error_message,
    r.kind              as return_kind,
    r.reference         as return_reference,
    r.received_at       as return_received_at,
    r.parsed            as return_parsed,
    app.batch_teletransmission_status(b.id) as status
  from public.transmission_batches b
  join public.transmission_batch_invoices bi on bi.batch_id = b.id
  join public.invoices i on i.id = bi.invoice_id
  left join public.transmission_files f on f.batch_id = b.id
  left join lateral (
    select t.* from public.transmissions t
    where t.batch_id = b.id order by t.attempt_number desc limit 1
  ) t on true
  left join lateral (
    select rf.* from public.return_files rf
    where rf.batch_id = b.id order by rf.received_at desc limit 1
  ) r on true;

comment on view public.teletransmissions is
  'Une ligne par facture transmise : lot, fichier B2, date d''envoi, statut déduit, identifiant rendu par le transport et dernier retour reçu. Vue et non table — les faits vivent dans transmission_batches, transmissions et return_files.';

revoke all on public.teletransmissions from public, anon;
grant select on public.teletransmissions to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. L'IMPORT SE SERT DU CLASSEUR, SANS LUI OBÉIR AVEUGLÉMENT
--
-- La nature du retour reste celle que l'appelant affirme quand il l'affirme.
-- Elle n'est proposée par `classify_return_file()` que lorsqu'il ne dit rien —
-- une relève automatique de boîte aux lettres, typiquement, qui ne sait pas
-- mieux que le classeur.
--
-- Le rattachement à la FACTURE n'est posé que si le lot n'en porte qu'une. La
-- consigne du plan de tests — « une facture, un lot, un fichier » — en fait la
-- règle en recette ; hors de ce cas, rattacher au hasard serait pire que ne
-- rien rattacher.
-- ---------------------------------------------------------------------------
create or replace function public.import_return_file(
  p_filename  text,
  p_content   text,
  p_kind      public.return_file_kind default null,
  p_reference text default ''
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
  v_row     public.return_files;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if coalesce(btrim(p_content), '') = '' then
    raise exception 'an empty return file carries nothing'
      using errcode = '22023', hint = 'empty_return_file';
  end if;

  v_sha := encode(extensions.digest(p_content, 'sha256'), 'hex');

  select * into v_row from public.return_files r
  where r.company_id = v_company and r.sha256 = v_sha;
  if found then
    return v_row;                 -- déjà relevé : rien à recréer
  end if;

  select * into v_guess from public.classify_return_file(p_filename, p_content);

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
    (company_id, kind, reference, filename, content, sha256, batch_id, invoice_id)
  values (v_company, v_kind, v_ref, p_filename, p_content, v_sha,
          v_guess.batch_id, v_invoice)
  returning * into v_row;

  return v_row;
end
$$;

comment on function public.import_return_file(text, text, public.return_file_kind, text) is
  'Enregistre un fichier retour relevé dans la boîte aux lettres. Idempotent par empreinte. La nature affirmée par l''appelant prime ; à défaut, celle que propose classify_return_file(), qui rend « inconnu » quand elle ne sait pas.';

revoke all on function public.import_return_file(text, text, public.return_file_kind, text) from public, anon;
grant execute on function public.import_return_file(text, text, public.return_file_kind, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 7. UN SEUL VOCABULAIRE DE STATUTS
--
-- `cnda_test_plan()` calculait le sien, avec des mots voisins mais différents —
-- « paiement » ici, « paye » là, « attente_retour » ici, « attente_rsp » là.
-- Deux vocabulaires pour la même réalité, c'est une divergence qui attend son
-- heure. Le registre des cas emprunte désormais celui du lot.
-- ---------------------------------------------------------------------------
create or replace function public.cnda_test_plan()
returns table (
  case_code         text,
  note_code         text,
  required_evidence text,
  selected_for_exam boolean,
  ps_number         text,
  invoice_number    text,
  batch_number      text,
  b2_file_id        text,
  sent_at           timestamptz,
  return_reference  text,
  status            text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select c.case_code, c.note_code, c.required_evidence, c.selected_for_exam,
         co.am_number,
         i.number,
         b.number,
         btrim(substring(split_part(f.content, E'\n', 1) from 50 for 6)),
         b.sent_at,
         coalesce(r.reference, ''),
         case
           when e.id is null then 'a_jouer'
           when b.id is null then 'facture_saisie'
           else app.batch_teletransmission_status(b.id)
         end
  from public.cnda_test_cases() c
  left join public.cnda_test_executions e
         on e.case_code = c.case_code and e.company_id = app.current_company_id()
  left join public.invoices i on i.id = e.invoice_id
  left join public.companies co on co.id = i.company_id
  left join lateral (
    select b.* from public.transmission_batches b
    join public.transmission_batch_invoices bi on bi.batch_id = b.id
    where bi.invoice_id = i.id
    order by b.created_at desc limit 1
  ) b on true
  left join public.transmission_files f on f.batch_id = b.id
  left join lateral (
    select rf.* from public.return_files rf
    where rf.batch_id = b.id order by rf.received_at desc limit 1
  ) r on true
  order by c.case_code;
$$;

comment on function public.cnda_test_plan() is
  'Le plan de tests personnalisé complété : une ligne par cas, avec la facture, le lot, l''identification de fichier, la date d''envoi, le retour reçu et le statut du lot — le même vocabulaire que la vue teletransmissions.';

revoke all on function public.cnda_test_plan() from public, anon;
grant execute on function public.cnda_test_plan() to authenticated, service_role;
