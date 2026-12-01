-- =============================================================================
-- 20260831090100_transmission_journal
-- Le journal des tentatives d'envoi et le registre des cas CNDA.
-- § 8 et § 11 de la spécification backend « Télétransmission CNDA sans OCT ».
-- Rollback : supabase/rollback/20260831090100_transmission_journal.sql
--
-- POURQUOI UN JOURNAL SÉPARÉ DU LOT
--
-- `transmission_batches.sent_at` ne dit qu'une chose : le lot est parti. Il ne
-- dit ni par quel transport, ni au bout de combien de tentatives, ni ce que le
-- serveur a répondu, ni pourquoi une tentative a échoué. La spécification le
-- pose en principe : « Ne pas utiliser un simple booléen sent=true », et
-- distinguer l'état du transport de l'état du traitement Assurance Maladie.
--
-- Le journal est donc une table d'ÉVÉNEMENTS, en append seulement : une
-- tentative ratée reste lisible après la tentative réussie qui la suit. C'est
-- ce qui permet d'expliquer au CNDA pourquoi un lot a été transmis deux fois.
--
-- LA COUTURE DE TRANSPORT
--
-- `transport` nomme le chemin emprunté. Aujourd'hui il n'en existe qu'un —
-- l'export manuel, où le fichier quitte l'application et part depuis un poste
-- raccordé au Réseau SESAM-Vitale. L'envoi SMTP direct est déclaré dans
-- l'énumération mais aucun code ne l'implémente : les paramètres réseau
-- (serveur, port, authentification, BAL émettrice) ne sont pas connus, et la
-- spécification est formelle — « Ne pas demander à Claude d'inventer ces
-- valeurs ». Le jour où ils arrivent, seule une implémentation de transport
-- s'ajoute ; ni le générateur B2 ni ce journal ne bougent.
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_type where typname = 'transmission_transport') then
    create type public.transmission_transport as enum ('manuel', 'smtp_cnda');
  end if;
  if not exists (select 1 from pg_type where typname = 'transmission_attempt_status') then
    -- `accepte` ne signifie PAS « facture acceptée par l'Assurance Maladie » :
    -- seulement que le transport a pris le message. Le sort des factures se lit
    -- dans les retours, jamais ici.
    create type public.transmission_attempt_status as enum ('accepte', 'refuse', 'erreur');
  end if;
end
$$;

create table if not exists public.transmissions (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null default app.current_company_id()
                      references public.companies (id) on delete cascade,
  batch_id       uuid not null,
  transport      public.transmission_transport not null,
  attempt_number integer not null check (attempt_number > 0),
  status         public.transmission_attempt_status not null,
  -- Empreinte du contenu réellement remis au transport. C'est elle qui
  -- rattache une tentative à un fichier, même si le lot est régénéré ensuite.
  content_sha256 text not null check (content_sha256 ~ '^[0-9a-f]{64}$'),
  -- Identifiant rendu par le transport, quand il en rend un. Vide pour l'export
  -- manuel, qui n'en produit aucun : le prétendre reviendrait à inventer.
  remote_message_id text not null default '',
  error_code     text not null default '',
  error_message  text not null default '',
  started_at     timestamptz not null default now(),
  completed_at   timestamptz,
  created_at     timestamptz not null default now(),
  unique (batch_id, attempt_number),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete cascade,
  -- Un échec sans motif est un échec qu'on ne saura pas corriger.
  constraint transmissions_failure_explained check (
    status = 'accepte' or btrim(error_message) <> ''
  )
);

create index if not exists transmissions_company_batch_idx
  on public.transmissions (company_id, batch_id, attempt_number desc);

comment on table public.transmissions is
  'Journal des tentatives d''envoi d''un lot, en append seulement. `accepte` signifie que le transport a pris le message, jamais que l''Assurance Maladie a accepté les factures.';

-- Une tentative constate ce qui s'est passé : elle ne se réécrit pas.
create or replace function app.forbid_transmission_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a transmission attempt is a fact, it cannot be changed'
    using errcode = '23514', hint = 'transmission_frozen';
end
$$;

drop trigger if exists transmissions_immutable on public.transmissions;
create trigger transmissions_immutable
  before update or delete on public.transmissions
  for each row execute function app.forbid_transmission_mutation();

alter table public.transmissions enable row level security;
revoke all on public.transmissions from public, anon, authenticated;
grant select on public.transmissions to authenticated;
grant all on public.transmissions to service_role;

drop policy if exists transmissions_select_own on public.transmissions;
create policy transmissions_select_own on public.transmissions
  for select to authenticated using (company_id = app.current_company_id());

-- ---------------------------------------------------------------------------
-- Enregistrer une tentative.
--
-- SECURITY DEFINER : c'est la seule porte d'écriture. L'application ne peut pas
-- fabriquer une tentative réussie qui n'a pas eu lieu, ni renuméroter les
-- essais — le rang est calculé ici.
--
-- Le contrôle avant envoi est REJOUÉ : une tentative acceptée ne s'enregistre
-- pas sur un fichier que `b2_file_preflight()` refuse. Sans cela, le journal
-- attesterait d'un envoi que le Frontal rejettera.
-- ---------------------------------------------------------------------------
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

  -- Une tentative acceptée fait passer le lot à « envoyé », par la fonction de
  -- cycle de vie et non par un UPDATE direct : c'est elle qui garde les
  -- transitions valides et refuse un lot trop ancien.
  if p_status = 'accepte' then
    perform public.set_transmission_batch_status(p_batch_id, 'envoye');
  end if;

  return v_row;
end
$$;

comment on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text) is
  'Enregistre une tentative d''envoi et, si elle est acceptée, fait passer le lot à « envoyé ». Rejoue le contrôle avant envoi : aucune tentative acceptée ne s''enregistre sur un fichier que b2_file_preflight() refuse.';

revoke all on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text) from public, anon;
grant execute on function public.record_transmission_attempt(uuid, public.transmission_transport, public.transmission_attempt_status, text, text, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- LE PLAN DE TESTS DU CNDA, TEL QU'IL EST PUBLIÉ
--
-- Les trente et une lignes du classeur « Plan de tests - CONVENTION TAXIS
-- Rev6 - HK INVEST - TSF », onglet « NOUVELLE CONVENTION TAXIS ». Ce sont des
-- constantes du package, pas des données de société : elles vivent dans une
-- fonction, comme `secured_billing_data()`.
--
-- La colonne « Pièces à fournir » est vide dans le classeur pour les cas non
-- passants et le test technique. Les consignes du cahier la remplissent :
-- « fournir, le cas échéant, les copies d'écran des messages d'erreur affichés
-- à l'utilisateur » pour les cas non passants, et « les éléments mettant en
-- évidence la prise en compte des retours » pour le test technique.
-- ---------------------------------------------------------------------------
create or replace function public.cnda_test_cases()
returns table (
  case_code       text,
  note_code       text,
  required_evidence text,
  selected_for_exam boolean
)
language sql
immutable
set search_path = ''
as $$
  select * from (values
    ('01', 'CONV', 'B2', false), ('02', 'CONV', 'B2', false),
    ('03', 'CONV', 'B2', false), ('04', 'CONV', 'B2', false),
    ('05', 'CONV', 'B2', false), ('06', 'CONV', 'B2', false),
    ('07', 'CONV', 'B2', false), ('08', 'CONV', 'B2', false),
    ('09', 'CONV', 'B2', false), ('10', 'CONV', 'B2', false),
    ('11', 'CONV', 'B2', false), ('12', 'CONV', 'B2', false),
    ('13', 'CONV', 'B2', false), ('14', 'CONV', 'B2', false),
    ('15',     'CONV',  'B2 + papier', true),
    ('15 Bis', 'CONV',  'B2',          true),
    ('16',     'CONV',  'B2 + papier', true),
    ('17',     'TP TP', 'B2',          false),
    ('18',     'TP TP', 'B2',          false),
    ('19',     'TP TP', 'B2 + papier', true),
    ('20',     'TP TP', 'B2',          true),
    ('21',     'TP TP', 'B2',          false),
    ('22',     'CONV',  'B2 + papier', true),
    ('23',     'CONV',  'B2 + papier', true),
    ('NP 01',  'Cas non passant', 'Copies d''écran', true),
    ('NP 02',  'Cas non passant', 'Copies d''écran', true),
    ('NP 03',  'Cas non passant', 'Copies d''écran', true),
    ('Tech 1', 'Gestion des messages de service', 'Copies d''écran', true)
  ) as t(case_code, note_code, required_evidence, selected_for_exam);
$$;

comment on function public.cnda_test_cases() is
  'Les 28 lignes du plan de tests personnalisé révision 6 : code du cas, nature, pièces à fournir et sélection pour l''examen de conformité.';

revoke all on function public.cnda_test_cases() from public, anon;
grant execute on function public.cnda_test_cases() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le rattachement d'une facture à un cas de test.
--
-- « Pour faciliter le traitement de votre dossier il serait souhaitable de
--   transmettre les factures, une par une (i.e. une facture, un lot, un
--   fichier). » Le registre matérialise ce lien, et c'est lui qui permet de
--   remplir le classeur sans se souvenir de quelle facture portait quel cas.
-- ---------------------------------------------------------------------------
create table if not exists public.cnda_test_executions (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null default app.current_company_id()
                    references public.companies (id) on delete cascade,
  case_code    text not null check (btrim(case_code) <> ''),
  invoice_id   uuid not null,
  editor_notes text not null default '',
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  -- Un cas de test ne se joue qu'une fois par dépôt ; le rejouer remplace le
  -- rattachement plutôt que d'en empiler deux, sans quoi le classeur porterait
  -- deux numéros de facture pour une même ligne.
  unique (company_id, case_code),
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete cascade
);

comment on table public.cnda_test_executions is
  'Rattachement d''une facture au cas du plan de tests CNDA qu''elle joue. Un cas, une facture, un lot, un fichier.';

alter table public.cnda_test_executions enable row level security;
revoke all on public.cnda_test_executions from public, anon, authenticated;
grant select, insert, update, delete on public.cnda_test_executions to authenticated;
grant all on public.cnda_test_executions to service_role;

drop policy if exists cnda_test_executions_own on public.cnda_test_executions;
create policy cnda_test_executions_own on public.cnda_test_executions
  for all to authenticated
  using (company_id = app.current_company_id())
  with check (company_id = app.current_company_id());

drop trigger if exists cnda_test_executions_touch_updated_at on public.cnda_test_executions;
create trigger cnda_test_executions_touch_updated_at
  before update on public.cnda_test_executions
  for each row execute function app.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Le classeur, prêt à recopier.
--
-- Une ligne par cas du plan, qu'il ait été joué ou non : c'est ce qui rend
-- visible ce qui reste à faire. Le statut se DÉDUIT des faits — fichier
-- produit, tentative acceptée, retour reçu — et n'est stocké nulle part, pour
-- qu'il ne puisse pas mentir.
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
           when e.id is null                      then 'a_jouer'
           when f.id is null                      then 'facture_saisie'
           when t.id is null                      then 'fichier_produit'
           when t.status <> 'accepte'             then 'envoi_refuse'
           when r.kind = 'message_service'        then 'message_de_service'
           when r.reference = '531'               then 'paiement'
           when r.reference = '900'               then 'rejet_ou_signalement'
           when r.id is not null                  then 'retour_recu'
           else 'attente_retour'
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
    select t.* from public.transmissions t
    where t.batch_id = b.id order by t.attempt_number desc limit 1
  ) t on true
  left join lateral (
    select rf.* from public.return_files rf
    where rf.batch_id = b.id order by rf.received_at desc limit 1
  ) r on true
  order by c.case_code;
$$;

comment on function public.cnda_test_plan() is
  'Le plan de tests personnalisé complété : une ligne par cas, avec la facture, le lot, l''identification de fichier, la date d''envoi, le retour reçu et un statut déduit des faits.';

revoke all on function public.cnda_test_plan() from public, anon;
grant execute on function public.cnda_test_plan() to authenticated, service_role;
