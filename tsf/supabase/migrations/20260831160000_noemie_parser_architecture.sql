-- =============================================================================
-- 20260831160000_noemie_parser_architecture
-- L'architecture des parseurs de retours, et le vide qu'elle assume.
-- Rollback : supabase/rollback/20260831160000_noemie_parser_architecture.sql
--
-- CE QUE LES DOCUMENTS CNDA CONFIRMENT
--
-- Volet technique § 1.3 : les retours se rangent en deux catégories, et pour
-- l'environnement Taxi les RSP portent les références NOEMIE 531 (paiements) et
-- 900 (rejets ou signalements). C'est tout ce qui est établi.
--
-- CE QU'ILS NE DISENT PAS, ET QUI N'EST DONC PAS ÉCRIT ICI
--
-- Aucun offset, aucune longueur, aucun code. L'ETS-DT-003, qui décrit le
-- contenu des fichiers de retour, n'a pas été communiqué. Inventer une position
-- de champ produirait un montant à l'air juste — pire qu'un montant absent.
--
-- D'où la forme retenue : un plan de zones VIDE mais réel, une famille de
-- parseurs DÉCLARÉE mais non implémentée, et une fonction qui dit à tout moment
-- ce qui manque et pourquoi. Le jour où l'ETS-DT-003 arrive, on remplit une
-- table et on écrit une fonction ; rien d'autre ne bouge.
--
-- TODO_GIE_VALIDATION : tout ce fichier.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- LES TROIS FAMILLES DE RETOURS
--
-- `return_files` porte déjà une nature et une référence. La catégorie les
-- combine en la seule notion dont un parseur a besoin : à quelle famille
-- appartient ce fichier.
-- ---------------------------------------------------------------------------
create or replace function public.return_category(
  p_kind      public.return_file_kind,
  p_reference text
)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_kind = 'message_service'            then 'ServiceMessage'
    when p_kind = 'rsp' and p_reference = '531' then 'PaymentReturn531'
    when p_kind = 'rsp' and p_reference = '900' then 'RejectionReturn900'
    else 'Unknown'
  end;
$$;

comment on function public.return_category(public.return_file_kind, text) is
  'Famille d''un retour : ServiceMessage, PaymentReturn531, RejectionReturn900, ou Unknown. C''est la seule notion dont un parseur a besoin.';

revoke all on function public.return_category(public.return_file_kind, text) from public, anon;
grant execute on function public.return_category(public.return_file_kind, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- LE REGISTRE DES PARSEURS
--
-- Il déclare ce qui existe, ce qui manque, et quel document débloquerait quoi.
-- Une table plutôt qu'un commentaire : l'écran de diagnostic doit pouvoir le
-- montrer, et le jour où un parseur est écrit, une ligne passe à `implemented`
-- sans qu'on ait à relire le code pour savoir où on en est.
-- ---------------------------------------------------------------------------
create table if not exists public.return_parsers (
  category          text primary key,
  parser_name       text not null,
  implemented       boolean not null default false,
  -- Le document qui manque. Vide quand rien ne manque.
  blocking_document text not null default '',
  note              text not null default ''
);

comment on table public.return_parsers is
  'Familles de retours et état de leur analyse. `implemented = false` avec un document bloquant nommé vaut mieux qu''un parseur écrit au jugé.';

alter table public.return_parsers enable row level security;
revoke all on public.return_parsers from public, anon, authenticated;
grant select on public.return_parsers to authenticated;
grant all on public.return_parsers to service_role;

drop policy if exists return_parsers_read on public.return_parsers;
create policy return_parsers_read on public.return_parsers
  for select to authenticated using (true);

insert into public.return_parsers (category, parser_name, implemented, blocking_document, note) values
  ('ServiceMessage', 'ServiceMessageParser', false, 'ETS-DT-003',
   'Le volet technique § 1.3 énonce les CAUSES d''un message de service — chiffrement, virus, en-tête SMTP, types 000 et 999 — mais pas la structure du fichier qui les rapporte.'),
  ('PaymentReturn531', 'PaymentReturn531Parser', false, 'ETS-DT-003',
   'Référence NOEMIE 531, paiements des prestations liquidées. Ni les zones, ni les codes de prestation ne sont documentés au dossier.'),
  ('RejectionReturn900', 'RejectionReturn900Parser', false, 'ETS-DT-003',
   'Référence NOEMIE 900. Le volet technique range REJETS et SIGNALEMENTS sous la même référence sans donner de quoi les distinguer : c''est le parseur qui le fera, pas le classement.')
on conflict (category) do update
  set parser_name = excluded.parser_name,
      blocking_document = excluded.blocking_document,
      note = excluded.note;

-- ---------------------------------------------------------------------------
-- LE PLAN DES ZONES, VIDE ET ASSUMÉ
--
-- Même forme que `b2_field_layout`, qui a fait ses preuves : les positions
-- vivent en table, jamais dans le code, et `confirmed` distingue ce qui est lu
-- d'une norme de ce qui est déduit.
--
-- La table est VIDE, et c'est le message : aucune position de retour NOEMIE
-- n'est connue. Elle existe pour que le jour venu, remplir une table suffise.
-- ---------------------------------------------------------------------------
create table if not exists public.noemie_field_layout (
  category   text not null references public.return_parsers (category) on delete cascade,
  record_type text not null,
  field_key  text not null,
  start_pos  integer not null check (start_pos >= 1),
  length     integer not null check (length >= 1),
  kind       text    not null check (kind in ('A', 'N')),
  source     text    not null,
  confirmed  boolean not null default false,
  primary key (category, record_type, field_key)
);

comment on table public.noemie_field_layout is
  'Plan des zones des fichiers de retour. VIDE tant que l''ETS-DT-003 n''a pas été communiqué : aucune position n''est devinée.';

alter table public.noemie_field_layout enable row level security;
revoke all on public.noemie_field_layout from public, anon, authenticated;
grant select on public.noemie_field_layout to authenticated;
grant all on public.noemie_field_layout to service_role;

drop policy if exists noemie_field_layout_read on public.noemie_field_layout;
create policy noemie_field_layout_read on public.noemie_field_layout
  for select to authenticated using (true);

-- ---------------------------------------------------------------------------
-- CE QUI MANQUE POUR ANALYSER, ET POURQUOI
--
-- Interrogeable par l'écran de diagnostic et par la fonction Edge. Elle répond
-- à une question précise : « ce retour, saura-t-on le lire ? »
-- ---------------------------------------------------------------------------
create or replace function public.return_parsing_readiness()
returns table (
  category          text,
  parser_name       text,
  implemented       boolean,
  documented_fields integer,
  blocking_document text,
  note              text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select p.category, p.parser_name, p.implemented,
         (select count(*)::int from public.noemie_field_layout l where l.category = p.category),
         p.blocking_document, p.note
  from public.return_parsers p
  order by p.category;
$$;

comment on function public.return_parsing_readiness() is
  'État de l''analyse des retours, famille par famille : parseur écrit ou non, zones documentées, document manquant. Répond à « ce retour, saura-t-on le lire ? ».';

revoke all on function public.return_parsing_readiness() from public, anon;
grant execute on function public.return_parsing_readiness() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- L'ANALYSE D'UN RETOUR, AIGUILLÉE PAR SA FAMILLE
--
-- Tant qu'aucun parseur n'est implémenté, elle consigne honnêtement pourquoi.
-- Le jour où l'un l'est, il s'insère ICI, et l'appelant ne change pas.
-- ---------------------------------------------------------------------------
create or replace function public.parse_return_file(p_return_file_id uuid)
returns public.return_files
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row      public.return_files;
  v_category text;
  v_parser   public.return_parsers;
begin
  select * into v_row from public.return_files r where r.id = p_return_file_id;
  if not found then
    raise exception 'return file not found'
      using errcode = 'P0002', hint = 'return_file_not_found';
  end if;

  v_category := public.return_category(v_row.kind, v_row.reference);

  if v_category = 'Unknown' then
    return public.record_return_parsing(
      p_return_file_id, false, 'FAMILLE_INCONNUE',
      'Le retour n''appartient à aucune famille connue : ni message de service, ni RSP 531 ou 900. Son contenu brut est conservé.');
  end if;

  select * into v_parser from public.return_parsers p where p.category = v_category;

  if not v_parser.implemented then
    return public.record_return_parsing(
      p_return_file_id, false, 'SPEC_ABSENTE',
      format('Famille %s reconnue, mais son parseur attend le document %s. Contenu brut conservé, aucune position devinée.',
             v_category, v_parser.blocking_document));
  end if;

  -- TODO_GIE_VALIDATION — l'aiguillage vers les parseurs réels s'écrira ici,
  -- une branche par famille, quand l'ETS-DT-003 en vigueur sera connu.
  raise exception 'parser % is declared implemented but no branch handles it', v_parser.parser_name
    using errcode = '0A000', hint = 'parser_not_wired';
end
$$;

comment on function public.parse_return_file(uuid) is
  'Analyse un retour selon sa famille. Tant qu''aucun parseur n''est écrit, consigne le motif et conserve le brut. Point d''insertion unique des parseurs à venir.';

revoke all on function public.parse_return_file(uuid) from public, anon;
grant execute on function public.parse_return_file(uuid) to authenticated, service_role;
