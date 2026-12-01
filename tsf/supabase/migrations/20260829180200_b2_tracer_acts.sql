-- =============================================================================
-- 20260829180200_b2_tracer_acts
-- Actes traceurs de la norme B2 : NXN, NXF, AB0, AB2, AB3, AB4, RX1 et TPR.
-- Rollback : supabase/rollback/20260829180200_b2_tracer_acts.sql
--
-- Source : cahier des charges consolidé § 6.6 et § 7.1, annexe B des codes.
--
-- Les traceurs ne facturent rien : leur prix unitaire vaut deux centimes, leur
-- taux zéro, leur dépense zéro. Ils DÉCRIVENT le contexte des trajets à
-- l'organisme, et leur absence ou leur duplication fait rejeter la facture.
-- =============================================================================

create or replace function public.b2_tracer_acts(p_invoice_id uuid)
returns table (
  code       text,
  quantity   integer,
  base_cents bigint,
  rank       integer
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  c_unit_cents constant bigint := 2;   -- 0,02 € imposé par le CDC
  v_invoice public.invoices;
  v_ids     uuid[];
  v_night   integer := 0;
  v_holiday integer := 0;
  v_ab0     integer := 0;
  v_ab2     integer := 0;
  v_ab3     integer := 0;
  v_ab4     integer := 0;
  v_rx1     integer := 0;
  v_refused boolean := false;
  r         record;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);
  if cardinality(v_ids) = 0 then
    return;
  end if;

  for r in
    select j.id, j.passenger_count, j.is_solo_long_distance, j.empty_leg_hospitalisation,
           p.surcharge
    from public.transport_jobs j
    join lateral app.trip_pricing(j.id, coalesce(v_invoice.forfait_kind, 'fx1')) p on true
    where j.id = any (v_ids)
  loop
    if r.surcharge = 'nuit'  then v_night   := v_night + 1;   end if;
    if r.surcharge = 'ferie' then v_holiday := v_holiday + 1; end if;
    if r.empty_leg_hospitalisation then v_rx1 := v_rx1 + 1;   end if;

    -- « Pour un trajet partagé avec segment seul ≥ seuil, seul AB0 porte
    -- l'information : ne pas ajouter AB2/AB3/AB4 pour ce trajet. »
    if r.is_solo_long_distance then
      v_ab0 := v_ab0 + 1;
    elsif r.passenger_count >= 4 then
      v_ab4 := v_ab4 + 1;
    elsif r.passenger_count = 3 then
      v_ab3 := v_ab3 + 1;
    elsif r.passenger_count = 2 then
      v_ab2 := v_ab2 + 1;
    end if;
  end loop;

  -- Le refus du transport partagé se déclare à la fin de la course. Il rend la
  -- facture hors tiers payant et exclut tout acte AB*.
  select bool_or(a.shared_transport_refused) into v_refused
  from public.transport_attestations a
  where a.transport_job_id = any (v_ids);
  v_refused := coalesce(v_refused, v_invoice.shared_transport_refused);

  if v_refused then
    v_ab0 := 0; v_ab2 := 0; v_ab3 := 0; v_ab4 := 0;
  end if;

  -- Ordre imposé : NXN, NXF, AB0, AB2, AB3, AB4, RX1, puis TPR en dernier.
  return query
  select t.code, t.quantity,
         (c_unit_cents * t.quantity)::bigint,
         t.rank
  from (
    values ('NXN', v_night,   1),
           ('NXF', v_holiday, 2),
           ('AB0', v_ab0,     3),
           ('AB2', v_ab2,     4),
           ('AB3', v_ab3,     5),
           ('AB4', v_ab4,     6),
           ('RX1', v_rx1,     7),
           ('TPR', case when v_refused then cardinality(v_ids) else 0 end, 8)
  ) as t(code, quantity, rank)
  where t.quantity > 0
  order by t.rank;
end
$$;

comment on function public.b2_tracer_acts(uuid) is
  'Actes traceurs d''une facture, dans l''ordre imposé. Un code n''apparaît jamais deux fois : les quantités sont agrégées.';

revoke all on function public.b2_tracer_acts(uuid) from public, anon;
grant execute on function public.b2_tracer_acts(uuid) to authenticated, service_role;
