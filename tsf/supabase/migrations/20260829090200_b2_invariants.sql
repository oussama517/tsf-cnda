-- =============================================================================
-- 20260829090200_b2_invariants
-- Invariants de la facturation B2 : totaux dérivés, statut propagé, immuabilité
-- d'une facture validée.
-- Rollback : supabase/rollback/20260829090200_b2_invariants.sql
--
-- Ces règles sont des triggers et non du code applicatif, pour une seule
-- raison : elles doivent tenir quelle que soit l'interface qui écrit — iOS,
-- Studio, psql ou un futur connecteur. Une facture télétransmise ne doit pas
-- pouvoir changer, même par erreur d'administration.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Totaux dérivés.
--
-- `invoices.amount_cents` est CONSERVÉ, mais cesse d'être saisi dès qu'une
-- ligne existe : il devient la somme des dépenses réelles. Tant qu'une facture
-- n'a aucune ligne — le cas du seed et des factures libres — sa valeur saisie
-- reste intacte. La bascule est donc progressive et ne réécrit rien.
-- ---------------------------------------------------------------------------
create or replace function app.recompute_invoice_totals(p_invoice_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_validated  timestamptz;
  v_line_count integer;
  v_total      bigint;
  v_trips      integer;
begin
  select i.validated_at into v_validated
  from public.invoices i where i.id = p_invoice_id;

  if not found then
    return;                       -- facture déjà supprimée : rien à recalculer
  end if;
  if v_validated is not null then
    return;                       -- figée : ses totaux ne bougent plus
  end if;

  select count(*), coalesce(sum(l.base_cents), 0)
    into v_line_count, v_total
  from public.invoice_lines l where l.invoice_id = p_invoice_id;

  select count(*) into v_trips
  from public.invoice_transports t where t.invoice_id = p_invoice_id;

  update public.invoices i
     set amount_cents = case when v_line_count > 0 then v_total else i.amount_cents end,
         trip_count   = v_trips
   where i.id = p_invoice_id
     and (i.trip_count is distinct from v_trips
          or (v_line_count > 0 and i.amount_cents is distinct from v_total));
end
$$;

comment on function app.recompute_invoice_totals(uuid) is
  'Recalcule amount_cents et trip_count depuis invoice_lines et invoice_transports. Sans effet sur une facture figée.';

create or replace function app.touch_invoice_totals()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform app.recompute_invoice_totals(
    case when tg_op = 'DELETE' then old.invoice_id else new.invoice_id end
  );
  return null;                    -- trigger AFTER : la valeur retournée est ignorée
end
$$;

drop trigger if exists invoice_lines_recompute on public.invoice_lines;
create trigger invoice_lines_recompute
  after insert or update or delete on public.invoice_lines
  for each row execute function app.touch_invoice_totals();

drop trigger if exists invoice_transports_recompute on public.invoice_transports;
create trigger invoice_transports_recompute
  after insert or update or delete on public.invoice_transports
  for each row execute function app.touch_invoice_totals();

-- ---------------------------------------------------------------------------
-- Statut propagé vers la table de liaison.
--
-- Le client ne renseigne jamais `invoice_transports.invoice_status` : il est
-- déduit de la facture. C'est ce qui rend fiable l'index partiel unique qui
-- interdit de facturer deux fois le même trajet.
-- ---------------------------------------------------------------------------
create or replace function app.set_invoice_transport_status()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_status public.invoice_status;
begin
  select i.status into v_status from public.invoices i where i.id = new.invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;
  new.invoice_status := v_status;
  return new;
end
$$;

drop trigger if exists invoice_transports_set_status on public.invoice_transports;
create trigger invoice_transports_set_status
  before insert or update on public.invoice_transports
  for each row execute function app.set_invoice_transport_status();

create or replace function app.sync_invoice_transport_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  update public.invoice_transports t
     set invoice_status = new.status
   where t.invoice_id = new.id
     and t.invoice_status is distinct from new.status;
  return null;
end
$$;

drop trigger if exists invoices_sync_transport_status on public.invoices;
create trigger invoices_sync_transport_status
  after update of status on public.invoices
  for each row execute function app.sync_invoice_transport_status();

-- ---------------------------------------------------------------------------
-- Immuabilité d'une facture validée.
--
-- Une facture porteuse d'un `validated_at` a été figée : son instantané existe,
-- son PDF a pu être produit et transmis. Seul son STATUT peut encore évoluer —
-- envoyée, payée, rejetée — parce que ces états décrivent le sort du document,
-- pas son contenu.
--
-- La comparaison se fait sur `to_jsonb(row)` privé des colonnes autorisées.
-- Écrite ainsi, la règle protège automatiquement toute colonne ajoutée plus
-- tard : on ne peut pas oublier de l'inscrire dans une liste.
--
-- Les colonnes GÉNÉRÉES sont écartées, pour une raison technique et non par
-- indulgence : dans un trigger BEFORE, PostgreSQL n'a pas encore calculé
-- `has_annex` ni `annex_sheet_count`, qui valent donc NULL dans NEW alors
-- qu'ils portent leur valeur dans OLD. Les comparer signalerait une
-- modification à chaque changement de statut. Rien n'est perdu : une colonne
-- générée dérive de colonnes protégées, elle ne peut pas varier seule. La
-- liste est lue dans le catalogue plutôt qu'écrite à la main, pour qu'une
-- colonne générée ajoutée plus tard ne rouvre pas le même piège.
-- ---------------------------------------------------------------------------
create or replace function app.guard_validated_invoice()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_skip text[];
begin
  if tg_op = 'DELETE' then
    if old.validated_at is not null then
      raise exception 'a validated invoice cannot be deleted'
        using errcode = '23514', hint = 'invoice_frozen';
    end if;
    return old;
  end if;

  if old.validated_at is null then
    return new;                   -- brouillon : librement modifiable
  end if;

  select coalesce(array_agg(a.attname::text), '{}'::text[]) into v_skip
  from pg_catalog.pg_attribute a
  where a.attrelid = 'public.invoices'::regclass
    and a.attnum > 0
    and not a.attisdropped
    and a.attgenerated <> '';

  v_skip := v_skip || array['status', 'updated_at'];

  if (to_jsonb(old) - v_skip) is distinct from (to_jsonb(new) - v_skip) then
    raise exception 'a validated invoice is immutable except for its status'
      using errcode = '23514', hint = 'invoice_frozen';
  end if;

  return new;
end
$$;

drop trigger if exists invoices_guard_validated on public.invoices;
create trigger invoices_guard_validated
  before update or delete on public.invoices
  for each row execute function app.guard_validated_invoice();

-- Les lignes et les trajets d'une facture figée le sont aussi : sans cela,
-- l'immuabilité de la facture serait contournable par sa périphérie.
create or replace function app.guard_frozen_invoice_children()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_invoice_id uuid := case when tg_op = 'DELETE' then old.invoice_id else new.invoice_id end;
  v_validated  timestamptz;
begin
  select i.validated_at into v_validated
  from public.invoices i where i.id = v_invoice_id;

  -- Facture absente : suppression en cascade depuis une facture non figée,
  -- puisqu'une facture figée refuse elle-même d'être supprimée.
  if not found then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  if v_validated is not null then
    -- Seule exception : la propagation du statut vers la table de liaison, qui
    -- ne touche pas au contenu facturé.
    if tg_op = 'UPDATE'
       and tg_table_name = 'invoice_transports'
       and (to_jsonb(old) - 'invoice_status') is not distinct from (to_jsonb(new) - 'invoice_status') then
      return new;
    end if;

    raise exception 'the content of a validated invoice is immutable'
      using errcode = '23514', hint = 'invoice_frozen';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end
$$;

drop trigger if exists invoice_lines_guard_frozen on public.invoice_lines;
create trigger invoice_lines_guard_frozen
  before insert or update or delete on public.invoice_lines
  for each row execute function app.guard_frozen_invoice_children();

drop trigger if exists invoice_transports_guard_frozen on public.invoice_transports;
create trigger invoice_transports_guard_frozen
  before insert or update or delete on public.invoice_transports
  for each row execute function app.guard_frozen_invoice_children();
