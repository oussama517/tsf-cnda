-- Rollback de 20260829120000_nir_control_key.
-- Rétablit la version stricte de app.guard_nir(), qui exige 15 caractères et ne
-- vérifie aucune clé. Aucune donnée n'est touchée ; les NIR à 13 caractères déjà
-- enregistrés resteront en base, mais ne pourront plus être modifiés.

create or replace function app.guard_nir()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_nir text := nullif(btrim(coalesce(new.nir, '')), '');
begin
  if v_nir is null then
    new.nir := null;
    return new;
  end if;

  v_nir := upper(replace(v_nir, ' ', ''));

  if v_nir !~ '^[1-8][0-9]{4}(2[AB]|[0-9]{2})[0-9]{8}$' then
    raise exception 'invalid NIR format'
      using errcode = '22023', hint = 'invalid_nir';
  end if;

  new.nir := v_nir;
  return new;
end
$$;

drop function if exists app.nir_control_key(text);
