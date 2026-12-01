-- =============================================================================
-- 20260829180000_tariff_parameters
-- Référentiel tarifaire à trois portées : national, organisme local d'AM de
-- l'ADS, département d'ADS.
-- Rollback : supabase/rollback/20260829180000_tariff_parameters.sql
--
-- POURQUOI CETTE TABLE ALORS QUE `company_tariffs` EXISTE
--
-- `company_tariffs` rattache un barème à une SOCIÉTÉ. Le mémento du cahier de
-- test CNDA et le § 9.1 du cahier des charges consolidé montrent que ce n'est
-- pas le bon axe :
--
--   * le tarif kilométrique dépend du DÉPARTEMENT d'ADS du véhicule ;
--   * le seuil de trajet seul et les suppléments forfaitaires dépendent de
--     l'ORGANISME LOCAL d'AM dont dépend l'ADS ;
--   * le forfait, les coefficients à vide, la majoration nuit/férié, les
--     abattements et le tarif TPMR sont NATIONAUX.
--
-- Deux sociétés d'une même caisse dupliqueraient la même ligne et divergeraient
-- à la première mise à jour. `company_tariffs` est CONSERVÉE — rien n'est
-- supprimé — mais cesse d'être la source de vérité du calcul.
--
-- § 9.1 du CDC : ces données « ne doivent pas pouvoir être modifiées par
-- l'utilisateur lors de la facturation ». La table n'est donc écrite par
-- personne d'autre que `service_role` : aucun rôle applicatif, pas même un
-- administrateur de société, n'y a de privilège d'écriture.
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_type where typname = 'tariff_scope') then
    create type public.tariff_scope as enum ('national', 'organisme', 'departement');
  end if;
end
$$;

create table if not exists public.tariff_parameters (
  id             uuid primary key default gen_random_uuid(),
  scope          public.tariff_scope not null,
  -- Vide pour le national ; code caisse à trois chiffres pour l'organisme ;
  -- code département pour la portée départementale.
  scope_value    text                not null default '',
  parameter_key  text                not null check (parameter_key ~ '^[a-z0-9_]{3,48}$'),
  -- Un paramètre est soit un montant en centimes, soit une valeur numérique
  -- (coefficient, pourcentage, seuil kilométrique). Jamais les deux, jamais
  -- aucun des deux : un paramètre sans valeur ne paramètre rien.
  value_cents    bigint,
  value_numeric  numeric(12,4),
  source         text                not null default '',
  effective_from date                not null,
  effective_to   date,
  created_at     timestamptz         not null default now(),
  updated_at     timestamptz         not null default now(),
  constraint tariff_parameters_scope_value_shape check (
    (scope = 'national'    and scope_value = '')
    or (scope = 'organisme'   and scope_value ~ '^[0-9]{3}$')
    or (scope = 'departement' and scope_value ~ '^([0-9]{2,3}|2[AB])$')
  ),
  constraint tariff_parameters_exactly_one_value check (
    (value_cents is not null) <> (value_numeric is not null)
  ),
  constraint tariff_parameters_range_order check (
    effective_to is null or effective_to > effective_from
  ),
  -- Deux valeurs concurrentes pour un même paramètre à une même date rendraient
  -- le calcul non déterministe. La contrainte l'interdit au niveau du moteur.
  constraint tariff_parameters_no_overlap exclude using gist (
    scope with =,
    scope_value with =,
    parameter_key with =,
    daterange(effective_from, effective_to, '[)') with &&
  )
);

create index if not exists tariff_parameters_lookup_idx
  on public.tariff_parameters (parameter_key, scope, scope_value, effective_from desc);

comment on table public.tariff_parameters is
  'Paramètres conventionnels versionnés. Écrits hors application : le CDC § 9.1 interdit leur forçage lors de la facturation.';

-- Même règle d'historisation que pour company_tariffs, exigée par le § 2.7 du
-- cahier de test : une valeur dont la date d'effet est atteinte a pu tarifer une
-- facture, la réécrire réécrirait l'histoire.
create or replace function app.guard_historised_parameter()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_skip text[] := array['effective_to', 'updated_at'];
begin
  if tg_op = 'DELETE' then
    if old.effective_from <= current_date then
      raise exception 'a tariff parameter that has taken effect cannot be deleted'
        using errcode = '23514', hint = 'parameter_historised';
    end if;
    return old;
  end if;

  if old.effective_from > current_date then
    return new;
  end if;

  if (to_jsonb(old) - v_skip) is distinct from (to_jsonb(new) - v_skip) then
    raise exception 'a tariff parameter that has taken effect is read-only'
      using errcode = '23514', hint = 'parameter_historised';
  end if;

  if old.effective_to is not null and new.effective_to is distinct from old.effective_to then
    raise exception 'the end date of a historised parameter cannot be moved'
      using errcode = '23514', hint = 'parameter_historised';
  end if;

  return new;
end
$$;

drop trigger if exists tariff_parameters_guard_historised on public.tariff_parameters;
create trigger tariff_parameters_guard_historised
  before update or delete on public.tariff_parameters
  for each row execute function app.guard_historised_parameter();

drop trigger if exists tariff_parameters_touch_updated_at on public.tariff_parameters;
create trigger tariff_parameters_touch_updated_at
  before update on public.tariff_parameters
  for each row execute function app.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Privilèges : lecture pour tous les membres, écriture pour personne.
--
-- Le référentiel n'appartient à aucune société : il n'y a donc PAS de RLS par
-- `company_id`. La RLS est activée avec une policy de lecture universelle, ce
-- qui est un choix explicite et non un oubli — ces valeurs sont publiques et
-- conventionnelles.
-- ---------------------------------------------------------------------------
alter table public.tariff_parameters enable row level security;
revoke all on public.tariff_parameters from public, anon, authenticated;
grant select on public.tariff_parameters to authenticated;
grant all on public.tariff_parameters to service_role;

drop policy if exists tariff_parameters_read_all on public.tariff_parameters;
create policy tariff_parameters_read_all on public.tariff_parameters
  for select to authenticated
  using (true);

-- ---------------------------------------------------------------------------
-- Résolution d'un paramètre.
--
-- La chaîne de repli va du plus spécifique au plus général : organisme, puis
-- département, puis national. Un paramètre national reste donc atteignable même
-- si aucune valeur locale n'a été publiée, et une valeur locale l'emporte
-- toujours sur la valeur nationale.
-- ---------------------------------------------------------------------------
create or replace function app.tariff_parameter(
  p_key          text,
  p_organisme    text default null,
  p_departement  text default null,
  p_on           date default current_date
)
returns public.tariff_parameters
language sql
stable
set search_path = ''
as $$
  select t.*
  from public.tariff_parameters t
  where t.parameter_key = p_key
    and t.effective_from <= p_on
    and (t.effective_to is null or t.effective_to > p_on)
    and (
      (t.scope = 'organisme'   and t.scope_value = coalesce(p_organisme, ''))
      or (t.scope = 'departement' and t.scope_value = coalesce(p_departement, ''))
      or t.scope = 'national'
    )
  order by case t.scope
             when 'organisme'   then 1
             when 'departement' then 2
             else 3
           end
  limit 1
$$;

comment on function app.tariff_parameter(text, text, text, date) is
  'Valeur applicable d''un paramètre, du plus spécifique au plus général : organisme, département, national.';

create or replace function app.tariff_cents(
  p_key text, p_organisme text default null, p_departement text default null,
  p_on date default current_date
)
returns bigint
language sql stable set search_path = ''
as $$ select (app.tariff_parameter(p_key, p_organisme, p_departement, p_on)).value_cents $$;

create or replace function app.tariff_numeric(
  p_key text, p_organisme text default null, p_departement text default null,
  p_on date default current_date
)
returns numeric
language sql stable set search_path = ''
as $$ select (app.tariff_parameter(p_key, p_organisme, p_departement, p_on)).value_numeric $$;

revoke all on function app.tariff_parameter(text, text, text, date) from public, anon;
revoke all on function app.tariff_cents(text, text, text, date) from public, anon;
revoke all on function app.tariff_numeric(text, text, text, date) from public, anon;
grant execute on function app.tariff_parameter(text, text, text, date) to authenticated, service_role;
grant execute on function app.tariff_cents(text, text, text, date) to authenticated, service_role;
grant execute on function app.tariff_numeric(text, text, text, date) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Lecture applicative : le barème réellement appliqué à un véhicule donné.
-- Sert l'affichage et la traçabilité, jamais la saisie.
-- ---------------------------------------------------------------------------
create or replace function public.applicable_tariff(
  p_vehicle_id uuid,
  p_on         date default current_date
)
returns table (parameter_key text, scope public.tariff_scope, scope_value text,
               value_cents bigint, value_numeric numeric, source text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_vehicle public.vehicles;
  v_key     text;
begin
  select * into v_vehicle from public.vehicles v where v.id = p_vehicle_id;
  if not found then
    raise exception 'vehicle not found'
      using errcode = 'P0002', hint = 'vehicle_not_found';
  end if;

  foreach v_key in array array[
    'forfait_fx1', 'forfait_fx2', 'forfait_distance_min_km',
    'tarif_km', 'seuil_trajet_seul_km',
    'supplement_forfaitaire_01', 'supplement_forfaitaire_02', 'supplement_forfaitaire_03',
    'majoration_nuit', 'majoration_ferie',
    'abattement_2_patients', 'abattement_3_patients', 'abattement_4_patients',
    'abattement_trajet_seul', 'tarif_tpmr',
    'vide_seuil_km', 'vide_coefficient_avant_seuil', 'vide_coefficient_apres_seuil'
  ]
  loop
    return query
      select p.parameter_key, p.scope, p.scope_value, p.value_cents, p.value_numeric, p.source
      from app.tariff_parameter(v_key, v_vehicle.ads_local_organisme, v_vehicle.ads_department, p_on) p
      where p.id is not null;
  end loop;
end
$$;

revoke all on function public.applicable_tariff(uuid, date) from public, anon;
grant execute on function public.applicable_tariff(uuid, date) to authenticated, service_role;
