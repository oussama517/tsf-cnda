-- =============================================================================
-- 20260829180300_b2_layout
-- Plan des enregistrements de la norme B2, et ce qui manque encore pour être
-- complet.
-- Rollback : supabase/rollback/20260829180300_b2_layout.sql
--
-- POURQUOI UNE TABLE PLUTÔT QUE DES CONSTANTES DANS LE CODE
--
-- Les documents disponibles — cahier des charges consolidé, annexe A — ne
-- donnent que les positions PROPRES AU TAXI. Le CDC renvoie explicitement à la
-- « norme B2 juin 2007 » et à l'« Annexe Facturation taxi 07/2021 » pour tout
-- le reste, et ces deux documents ne sont pas fournis.
--
-- Deviner ces positions en silence produirait un fichier plausible et faux. Les
-- inscrire dans une table les rend visibles, interrogeables et corrigibles sans
-- toucher au générateur : `confirmed = false` signale exactement ce qui reste à
-- renseigner, et `public.b2_layout_gaps()` en donne la liste.
-- =============================================================================

create table if not exists public.b2_field_layout (
  record_type text    not null,
  field_key   text    not null,
  start_pos   integer not null check (start_pos >= 1),
  length      integer not null check (length >= 1),
  -- 'A' cadré à gauche et complété d'espaces ; 'N' cadré à droite et complété
  -- de zéros, comme le veut la norme.
  kind        char(1) not null check (kind in ('A', 'N')),
  source      text    not null default '',
  confirmed   boolean not null default false,
  primary key (record_type, field_key),
  constraint b2_field_layout_within_record check (start_pos + length - 1 <= 128)
);

comment on table public.b2_field_layout is
  'Plan des enregistrements B2. `confirmed = false` signale une position déduite, à valider contre la norme B2 juin 2007.';

alter table public.b2_field_layout enable row level security;
revoke all on public.b2_field_layout from public, anon, authenticated;
grant select on public.b2_field_layout to authenticated;
grant all on public.b2_field_layout to service_role;

drop policy if exists b2_field_layout_read_all on public.b2_field_layout;
create policy b2_field_layout_read_all on public.b2_field_layout
  for select to authenticated using (true);

-- ---------------------------------------------------------------------------
-- Positions citées par les sources fournies : confirmées.
-- ---------------------------------------------------------------------------
insert into public.b2_field_layout (record_type, field_key, start_pos, length, kind, source, confirmed)
values
  ('000', 'numero_emetteur',        6,  14, 'A', 'Volet technique CNDA § 1.2.4', true),
  ('000', 'numero_destinataire',   28,  14, 'A', 'Volet technique CNDA / ETS-DT-003', true),
  ('000', 'zone_message',          92,  37, 'A', 'Volet technique CNDA § 1.2.4', true),

  ('2',  'numero_facture',         27,   9, 'N', 'CDC consolidé annexe A', true),
  ('2',  'date_facturation',       40,   6, 'N', 'CDC consolidé annexe A', true),

  ('2A', 'prescripteur_am',        59,   9, 'A', 'CDC consolidé § 6.2', true),
  ('2A', 'date_prescription',      68,   6, 'N', 'CDC consolidé § 6.2', true),
  ('2A', 'specialite_prescripteur',113,  2, 'N', 'CDC consolidé § 6.2', true),
  ('2A', 'destinataire_reglement', 115,  2, 'N', 'CDC consolidé § 6.2', true),
  ('2A', 'type_contrat_oc',        117,  2, 'N', 'CDC consolidé § 6.2', true),
  ('2A', 'numero_oc',              119, 10, 'A', 'CDC consolidé § 6.2', true),

  ('2E', 'rpps_prescripteur',       37, 11, 'A', 'CDC consolidé § 6.2', true),
  ('2E', 'identifiant_structure',   48, 14, 'A', 'CDC consolidé § 6.2', true),

  ('4U', 'sequence',                37,  2, 'N', 'CDC consolidé § 6.3', true),
  ('4U', 'date_depart',             39,  6, 'N', 'CDC consolidé § 6.3', true),
  ('4U', 'heure_depart',            45,  4, 'N', 'CDC consolidé § 6.3', true),
  ('4U', 'lieu_depart',             49,  5, 'A', 'CDC consolidé § 6.3', true),
  ('4U', 'immatriculation',         54,  9, 'A', 'CDC consolidé § 6.3', true),
  ('4U', 'nom_conducteur',          63,  8, 'A', 'CDC consolidé § 6.3', true),
  ('4U', 'heure_arrivee',           91,  4, 'N', 'CDC consolidé § 6.3', true),
  ('4U', 'lieu_arrivee',            95,  5, 'A', 'CDC consolidé § 6.3', true),
  ('4U', 'nombre_malades',         100,  1, 'N', 'CDC consolidé § 6.3', true),
  ('4U', 'distance_reelle',        113,  4, 'N', 'CDC consolidé § 6.3', true),
  ('4U', 'utilisation_distancier', 117,  1, 'A', 'Annexe géolocalisation 2015', true),
  ('4U', 'niveau_certification',   118,  1, 'N', 'Annexe géolocalisation 2015', true),

  ('4', 'numero_executant',         55,  9, 'A', 'CDC consolidé annexe A', true),
  ('4', 'date_acte',                68,  6, 'N', 'CDC consolidé annexe A', true),
  ('4', 'quantite',                 79,  2, 'N', 'CDC consolidé annexe A', true),
  ('4', 'coefficient',              81,  6, 'N', 'CDC consolidé annexe A', true),
  ('4', 'denombrement',             87,  2, 'N', 'CDC consolidé annexe A', true),
  ('4', 'prix_unitaire',            89,  7, 'N', 'CDC consolidé annexe A', true),
  ('4', 'base_remboursement',       96,  7, 'N', 'CDC consolidé annexe A', true),
  ('4', 'taux_remboursement',      103,  3, 'N', 'CDC consolidé annexe A', true),
  ('4', 'montant_amo',             106,  7, 'N', 'CDC consolidé annexe A', true),
  ('4', 'depense',                 113,  7, 'N', 'CDC consolidé annexe A', true),
  ('4', 'qualificatif_depense',    120,  1, 'A', 'CDC consolidé annexe A', true),
  ('4', 'montant_amc',             122,  7, 'N', 'CDC consolidé annexe A', true),

  ('5', 'total_facture',            58,  8, 'N', 'CDC consolidé § 6.7', true),
  ('5', 'total_amo',                66,  8, 'N', 'CDC consolidé § 6.7', true),
  ('5', 'participation_assure',     74,  8, 'N', 'CDC consolidé § 6.7', true),
  ('5', 'total_amc',                82,  8, 'N', 'CDC consolidé § 6.7', true),

  ('6', 'numero_agrement',          61, 12, 'A', 'Volet technique CNDA § 1.2.4', true)
on conflict (record_type, field_key) do update
  set start_pos = excluded.start_pos,
      length    = excluded.length,
      kind      = excluded.kind,
      source    = excluded.source,
      confirmed = excluded.confirmed;

-- ---------------------------------------------------------------------------
-- Positions DÉDUITES, à confirmer contre la norme B2 juin 2007.
--
-- Elles sont indispensables pour produire un fichier structurellement complet,
-- mais aucune source fournie ne les donne. Elles sont marquées non confirmées
-- afin qu'aucun lecteur ne les prenne pour acquises, et corrigibles par un
-- simple UPDATE — le générateur lit ce plan, il ne code aucune position.
-- ---------------------------------------------------------------------------
insert into public.b2_field_layout (record_type, field_key, start_pos, length, kind, source, confirmed)
values
  ('000', 'date_creation',           20,  6, 'N', 'Déduit — à confirmer', false),
  ('000', 'numero_lot',              42,  6, 'N', 'Déduit — à confirmer', false),
  ('2',   'nir_beneficiaire',         4, 13, 'A', 'Déduit — à confirmer', false),
  ('2',   'cle_nir',                 17,  2, 'N', 'Déduit — à confirmer', false),
  ('2',   'rang_naissance',          19,  1, 'N', 'Déduit — à confirmer', false),
  ('2',   'code_regime',             20,  2, 'N', 'Déduit — à confirmer', false),
  ('2',   'code_caisse',             22,  3, 'N', 'Déduit — à confirmer', false),
  ('2',   'code_centre',             52,  4, 'N', 'Déduit — à confirmer', false),
  ('2',   'date_naissance',          46,  6, 'N', 'Déduit — à confirmer', false),
  ('2',   'nature_assurance',        56,  2, 'N', 'Déduit — à confirmer', false),
  ('2',   'code_exoneration',        58,  1, 'N', 'Déduit — à confirmer', false),
  ('4',   'code_acte',               64,  4, 'A', 'Déduit — à confirmer', false),
  ('4A',  'code_acte',               64,  4, 'A', 'Déduit — à confirmer', false),
  ('4T',  'code_acte',               64,  4, 'A', 'Déduit — à confirmer', false),
  ('999', 'nombre_enregistrements',   4,  7, 'N', 'Déduit — à confirmer', false),
  ('999', 'total_fichier',           11,  8, 'N', 'Déduit — à confirmer', false)
on conflict (record_type, field_key) do update
  set start_pos = excluded.start_pos,
      length    = excluded.length,
      kind      = excluded.kind,
      source    = excluded.source,
      confirmed = excluded.confirmed;

-- Les types 4A et 4T partagent le plan monétaire du type 4.
insert into public.b2_field_layout (record_type, field_key, start_pos, length, kind, source, confirmed)
select t.record_type, l.field_key, l.start_pos, l.length, l.kind, l.source, l.confirmed
from public.b2_field_layout l
cross join (values ('4A'), ('4T')) as t(record_type)
where l.record_type = '4'
on conflict (record_type, field_key) do update
  set start_pos = excluded.start_pos,
      length    = excluded.length,
      kind      = excluded.kind,
      source    = excluded.source,
      confirmed = excluded.confirmed;

-- ---------------------------------------------------------------------------
-- Ce qu'il reste à obtenir pour un fichier pleinement conforme.
-- ---------------------------------------------------------------------------
create or replace function public.b2_layout_gaps()
returns table (record_type text, field_key text, start_pos integer, length integer, source text)
language sql
stable
security invoker
set search_path = ''
as $$
  select l.record_type, l.field_key, l.start_pos, l.length, l.source
  from public.b2_field_layout l
  where not l.confirmed
  order by l.record_type, l.start_pos
$$;

comment on function public.b2_layout_gaps() is
  'Positions déduites faute de la norme B2 juin 2007. À confirmer avant tout dépôt de conformité.';

revoke all on function public.b2_layout_gaps() from public, anon;
grant execute on function public.b2_layout_gaps() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Écriture d'un champ dans un enregistrement de 128 caractères.
-- ---------------------------------------------------------------------------
create or replace function app.b2_blank(p_type text)
returns text
language sql
immutable
set search_path = ''
as $$
  select rpad(rpad(p_type, 3, ' '), 128, ' ')
$$;

create or replace function app.b2_set(
  p_record      text,
  p_record_type text,
  p_field_key   text,
  p_value       text
)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_layout public.b2_field_layout;
  v_value  text := coalesce(p_value, '');
begin
  select * into v_layout
  from public.b2_field_layout l
  where l.record_type = p_record_type and l.field_key = p_field_key;

  if not found then
    -- Un champ absent du plan est une erreur de programmation, pas une donnée
    -- manquante : le signaler vaut mieux que d'écrire à côté.
    raise exception 'unknown B2 field %.%', p_record_type, p_field_key
      using errcode = '22023', hint = 'unknown_b2_field';
  end if;

  if v_layout.kind = 'N' then
    v_value := lpad(regexp_replace(v_value, '[^0-9]', '', 'g'), v_layout.length, '0');
  else
    v_value := rpad(v_value, v_layout.length, ' ');
  end if;
  -- Tronquer plutôt que déborder : un champ trop long décalerait tout le reste
  -- de l'enregistrement.
  v_value := substring(v_value from 1 for v_layout.length);

  return overlay(p_record placing v_value from v_layout.start_pos for v_layout.length);
end
$$;

revoke all on function app.b2_blank(text) from public, anon;
revoke all on function app.b2_set(text, text, text, text) from public, anon;
grant execute on function app.b2_blank(text) to authenticated, service_role;
grant execute on function app.b2_set(text, text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Chevauchements.
--
-- Un champ déduit posé sur un champ confirmé écrase une donnée certaine par une
-- donnée supposée — c'est exactement l'erreur qui a coûté deux caractères au
-- numéro de facture avant d'être détectée. La fonction rend le contrôle
-- exécutable ; le test 14 le rend obligatoire.
-- ---------------------------------------------------------------------------
create or replace function public.b2_layout_overlaps()
returns table (record_type text, field_a text, field_b text)
language sql
stable
security invoker
set search_path = ''
as $$
  select a.record_type, a.field_key, b.field_key
  from public.b2_field_layout a
  join public.b2_field_layout b
    on b.record_type = a.record_type
   and b.field_key > a.field_key
   and int4range(a.start_pos, a.start_pos + a.length)
       && int4range(b.start_pos, b.start_pos + b.length)
  order by a.record_type, a.start_pos
$$;

comment on function public.b2_layout_overlaps() is
  'Champs B2 dont les intervalles se recouvrent. Doit toujours renvoyer zéro ligne.';

revoke all on function public.b2_layout_overlaps() from public, anon;
grant execute on function public.b2_layout_overlaps() to authenticated, service_role;
