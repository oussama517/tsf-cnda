-- =============================================================================
-- Rollback de 20260830150000_weekend_surcharge.
--
-- Restitue la fonction de 20260829180100_pricing_engine : majorité de durée
-- pour la nuit ET pour le dimanche/férié, aucune majoration le samedi.
-- =============================================================================

create or replace function app.trip_time_context(
  p_departure timestamptz,
  p_arrival   timestamptz,
  p_timezone  text,
  p_department text default null
)
returns public.transport_surcharge
language plpgsql
stable
set search_path = ''
as $$
declare
  v_start timestamp := p_departure at time zone coalesce(p_timezone, 'Europe/Paris');
  v_end   timestamp := coalesce(p_arrival at time zone coalesce(p_timezone, 'Europe/Paris'),
                                p_departure at time zone coalesce(p_timezone, 'Europe/Paris'));
  v_night_from numeric := coalesce(app.tariff_numeric('nuit_heure_debut'), 20);
  v_night_to   numeric := coalesce(app.tariff_numeric('nuit_heure_fin'), 8);
  v_cursor timestamp;
  v_minutes_total integer := 0;
  v_minutes_night integer := 0;
  v_minutes_holiday integer := 0;
  v_hour numeric;
begin
  if v_end < v_start then
    v_end := v_start;
  end if;

  v_cursor := v_start;
  while v_cursor < v_end loop
    v_minutes_total := v_minutes_total + 1;
    v_hour := extract(hour from v_cursor);
    if v_hour >= v_night_from or v_hour < v_night_to then
      v_minutes_night := v_minutes_night + 1;
    end if;
    if extract(dow from v_cursor) = 0
       or app.is_french_holiday(v_cursor::date, p_department) then
      v_minutes_holiday := v_minutes_holiday + 1;
    end if;
    v_cursor := v_cursor + interval '1 minute';
  end loop;

  if v_minutes_total = 0 then
    v_hour := extract(hour from v_start);
    if extract(dow from v_start) = 0 or app.is_french_holiday(v_start::date, p_department) then
      return 'ferie';
    elsif v_hour >= v_night_from or v_hour < v_night_to then
      return 'nuit';
    else
      return 'aucune';
    end if;
  end if;

  if v_minutes_holiday * 2 > v_minutes_total then
    return 'ferie';
  elsif v_minutes_night * 2 > v_minutes_total then
    return 'nuit';
  else
    return 'aucune';
  end if;
end
$$;
