-- =============================================================================
-- 20260903110000_retention_and_cascade_guards
-- Le fichier émis et les retours reçus deviennent indestructibles, et la
-- rétention se dit.
-- Rollback : supabase/rollback/20260903110000_retention_and_cascade_guards.sql
--
-- L'ASYMÉTRIE QUE CE LOT SUPPRIME
--
-- Le journal des tentatives refusait `update` ET `delete` : une tentative est un
-- fait. Le FICHIER ÉMIS, lui, ne refusait que `update`. La pièce à conviction
-- était donc plus fragile que la trace de l'envoi, alors que c'est elle que le
-- CNDA demande à voir et elle qui permet de traiter les RSP.
--
-- Deux chemins l'exposaient :
--
--   * une suppression directe sous `service_role` — le rôle applicatif
--     `authenticated` n'a jamais eu que le `select`, aucune policy DELETE
--     n'existant sur ces tables ;
--   * une CASCADE depuis `transmission_batches`, dont la clé étrangère était
--     déclarée `on delete cascade`. Supprimer un lot emportait son fichier.
--
-- Le second chemin méritait mieux qu'un déclencheur : la clé étrangère passe en
-- `restrict`, de sorte que l'intention se lise dans le schéma. Le déclencheur
-- reste, pour la suppression directe.
--
-- CE QUE DIT LA RÈGLE DE RÉTENTION
--
-- ETS-DT-003 v02.20 § 3.2 : « Le fichier doit être sauvegardé à des fins
-- d'analyse […] ou pour permettre le traitement des RSP. Cette sauvegarde doit
-- être conservée tant qu'un ARL positif n'est pas reçu […]. Sauf pour les flux
-- Autres PS, pour lesquels il n'y a pas d'ARL envoyé par les AMO. »
--
-- Et § 3.1.1, sur les lots : « les "Autres PS" ne reçoivent pas d'ARL. Il est
-- recommandé de conserver les lots tant qu'ils n'ont pas fait l'objet d'un RSP
-- de paiement. »
--
-- Notre échéance n'est donc pas un ARL — il n'en existe pas pour nous — mais le
-- RSP de paiement. `batch_retention_status()` le dit lot par lot. Aucune purge
-- n'est écrite ici : il n'y a rien à purger tant que rien n'a été payé, et une
-- purge qu'on n'a pas besoin d'écrire est une purge qui ne peut pas se tromper.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- La cascade, d'abord, parce qu'elle est silencieuse.
-- ---------------------------------------------------------------------------
-- Le nom des clés étrangères composites est engendré par PostgreSQL : le
-- deviner marcherait aujourd'hui et casserait le jour où une table serait
-- recréée autrement. On le retrouve.
do $$
declare
  v_table text;
  v_name  text;
begin
  foreach v_table in array array['transmission_files', 'transmissions']
  loop
    select con.conname into v_name
    from pg_constraint con
    join pg_class c on c.oid = con.conrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = v_table
      and con.contype = 'f'
      and con.confrelid = 'public.transmission_batches'::regclass;

    if v_name is not null then
      execute format('alter table public.%I drop constraint %I', v_table, v_name);
    end if;

    execute format(
      'alter table public.%I add constraint %I foreign key (batch_id, company_id) '
      || 'references public.transmission_batches (id, company_id) on delete restrict',
      v_table, v_table || '_batch_company_fkey');
  end loop;
end
$$;

comment on constraint transmission_files_batch_company_fkey on public.transmission_files is
  'RESTRICT et non CASCADE : supprimer un lot ne doit pas emporter le fichier qui prouve ce qui a été transmis.';

-- ---------------------------------------------------------------------------
-- Le fichier émis est un fait, au même titre qu'une tentative.
--
-- Le déclencheur existant ne couvrait que `update`. Le message distingue les
-- deux cas : « immuable » et « indestructible » ne se corrigent pas pareil.
-- ---------------------------------------------------------------------------
create or replace function app.forbid_transmission_file_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'a transmitted B2 file cannot be deleted'
      using errcode = '23514', hint = 'b2_file_indestructible';
  end if;
  raise exception 'a generated B2 file is immutable'
    using errcode = '23514', hint = 'b2_file_immutable';
end
$$;

drop trigger if exists transmission_files_immutable on public.transmission_files;
create trigger transmission_files_immutable
  before update or delete on public.transmission_files
  for each row execute function app.forbid_transmission_file_mutation();

-- ---------------------------------------------------------------------------
-- LES RETOURS, EUX, ÉTAIENT DÉJÀ PROTÉGÉS.
--
-- Vérification faite sur la base : `return_files_immutable` couvre depuis
-- l'origine DELETE et UPDATE, refuse la suppression avec le motif
-- `return_file_frozen`, et n'autorise en modification qu'une liste explicite de
-- colonnes — l'accusé de prise en compte et le résultat d'analyse.
--
-- Rien n'est donc ajouté ici. L'asymétrie ne portait que sur le fichier émis,
-- et c'est elle seule que ce lot corrige.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Les références NOEMIE valant paiement, en table plutôt qu'en dur.
--
-- ARBITRAGE : pour le périmètre CNDA Taxi, la référence de paiement est 531 et
-- celle de rejet ou signalement 900. ETS-DT-003 § 4.1.3 donne 576 et 900 pour
-- la catégorie « autres PS », et § 4.2.4.2 range 576 et 578 sous « paiement » ;
-- le volet technique du cahier CNDA Taxi donne 531. Les deux documents portent
-- sur le même champ et se contredisent.
--
-- La règle du projet tranche : le cahier CNDA Taxi prime lorsqu'il est plus
-- précis que les documents généraux du GIE. 531 est donc la valeur retenue, et
-- 576 reste consignée ici comme la référence GIE, désactivée, pour que la
-- production hors CNDA n'ait rien à redécouvrir.
--
-- Aucune position NOEMIE n'est devinée au passage : ce qui est en table est une
-- RÉFÉRENCE, pas un offset. Les offsets appartiennent à la norme NOEMIE-PS, qui
-- n'a pas été communiquée.
-- ---------------------------------------------------------------------------
create table if not exists public.noemie_payment_references (
  reference text primary key check (reference ~ '^[0-9]{3,4}$'),
  scope     text not null check (btrim(scope) <> ''),
  active    boolean not null default true,
  source    text not null check (btrim(source) <> '')
);

alter table public.noemie_payment_references enable row level security;
revoke all on public.noemie_payment_references from public, anon, authenticated;
grant select on public.noemie_payment_references to authenticated;
grant all on public.noemie_payment_references to service_role;

drop policy if exists noemie_payment_references_read on public.noemie_payment_references;
create policy noemie_payment_references_read on public.noemie_payment_references
  for select to authenticated using (true);

insert into public.noemie_payment_references (reference, scope, active, source) values
  ('531', 'CNDA Taxi', true,
   'Volet technique du cahier de tests CNDA Taxi. Référence retenue pour la certification.'),
  ('576', 'Autres PS (GIE)', false,
   'ETS-DT-003 v02.20 § 4.1.3 et § 4.2.4.2. Non retenue pour le périmètre CNDA Taxi.')
on conflict (reference) do update
  set scope = excluded.scope, active = excluded.active, source = excluded.source;

comment on table public.noemie_payment_references is
  'Références NOEMIE valant paiement. 531 est la valeur retenue pour le périmètre CNDA Taxi ; 576 est la valeur GIE des « autres PS », consignée et désactivée. Une référence, jamais un offset : les positions appartiennent à la norme NOEMIE-PS, non communiquée.';

-- Seules les références actives comptent : la vue est ce que le reste du code
-- interroge, pour n'avoir jamais à se souvenir du filtre.
create or replace view public.noemie_payment_references_active
with (security_invoker = true) as
  select reference, scope, source
  from public.noemie_payment_references
  where active;

grant select on public.noemie_payment_references_active to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- L'état de rétention d'un lot, en toutes lettres.
--
-- La fonction ne purge rien et n'autorise rien : elle CONSTATE. C'est
-- exactement ce dont on a besoin aujourd'hui — savoir, lot par lot, si
-- l'obligation de conservation est éteinte — sans écrire une purge dont
-- personne n'a l'usage.
-- ---------------------------------------------------------------------------
create or replace function public.batch_retention_status(p_batch_id uuid)
returns table (
  batch_number      text,
  file_kept         boolean,
  payment_received  boolean,
  payment_reference text,
  may_purge         boolean,
  rationale         text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_batch   public.transmission_batches;
  v_file    boolean;
  v_pay     public.return_files;
begin
  select b.* into v_batch
  from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  v_file := exists (
    select 1 from public.transmission_files f where f.batch_id = p_batch_id);

  -- « 531 = paiement » pour le périmètre CNDA Taxi. La valeur vit dans
  -- `noemie_payment_references`, jamais en dur dans une condition.
  select r.* into v_pay
  from public.return_files r
  where r.batch_id = p_batch_id
    and r.company_id = v_company
    and r.reference in (select n.reference from public.noemie_payment_references_active n)
  order by r.received_at desc
  limit 1;

  return query select
    v_batch.number,
    v_file,
    v_pay.id is not null,
    coalesce(v_pay.reference, ''),
    v_pay.id is not null,
    case
      when not v_file then
        'Aucun fichier n''a été produit pour ce lot : il n''y a rien à conserver.'
      when v_pay.id is not null then
        format('Un RSP de paiement (référence %s) a été reçu le %s : l''obligation de conservation d''ETS-DT-003 § 3.1.1 est éteinte.',
               v_pay.reference, to_char(v_pay.received_at, 'DD/MM/YYYY'))
      else
        'Aucun RSP de paiement reçu. ETS-DT-003 § 3.1.1 recommande de conserver le lot tant qu''il n''en a pas fait l''objet — il n''y a pas d''ARL pour les « autres PS » qui viendrait solder l''attente plus tôt.'
    end;
end
$$;

comment on function public.batch_retention_status(uuid) is
  'Constate si l''obligation de conservation d''un lot est éteinte, c''est-à-dire si un RSP de paiement a été reçu (ETS-DT-003 § 3.1.1). Ne purge rien : les fichiers et les retours sont indestructibles par déclencheur.';

revoke all on function public.batch_retention_status(uuid) from public, anon;
grant execute on function public.batch_retention_status(uuid) to authenticated, service_role;

