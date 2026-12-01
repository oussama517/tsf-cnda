-- =============================================================================
-- 20260829120000_nir_control_key
-- Accepte le NIR à 13 caractères et vérifie la clé quand les 15 sont fournis.
-- Rollback : supabase/rollback/20260829120000_nir_control_key.sql
--
-- POURQUOI
--
-- Le formulaire 606b réserve deux cases distinctes : le numéro d'immatriculation
-- (13 caractères) et sa clé (2 chiffres). Le prototype iOS ne saisit que les 13
-- premiers ; la version précédente de app.guard_nir() en exigeait 15 et aurait
-- refusé toute fiche existante. Les deux longueurs sont désormais acceptées.
--
-- Quand la clé est fournie, elle est VÉRIFIÉE. C'est le contrôle le plus
-- rentable de toute la chaîne : un NIR mal saisi passe tous les autres filtres
-- et ne se manifeste qu'au rejet NOEMIE, des semaines plus tard. La clé le
-- rattrape à la frappe.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Clé de contrôle : 97 - (NIR mod 97).
--
-- La Corse fait exception : son département s'écrit 2A ou 2B, qui ne sont pas
-- des chiffres. La règle officielle substitue 19 puis retranche 1 000 000, ou
-- 18 puis retranche 2 000 000. La substitution est sûre ici : les seules
-- lettres possibles d'un NIR sont ces deux-là, et seulement en position 6-7.
-- ---------------------------------------------------------------------------
create or replace function app.nir_control_key(p_nir13 text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_value numeric;
begin
  if p_nir13 ~ '^[0-9]{5}2A[0-9]{6}$' then
    v_value := replace(p_nir13, '2A', '19')::numeric - 1000000;
  elsif p_nir13 ~ '^[0-9]{5}2B[0-9]{6}$' then
    v_value := replace(p_nir13, '2B', '18')::numeric - 2000000;
  elsif p_nir13 ~ '^[0-9]{13}$' then
    v_value := p_nir13::numeric;
  else
    return null;
  end if;

  return (97 - mod(v_value, 97))::integer;
end
$$;

comment on function app.nir_control_key(text) is
  'Clé de contrôle d''un NIR de 13 caractères. NULL si la forme est invalide.';

revoke all on function app.nir_control_key(text) from public, anon;
grant execute on function app.nir_control_key(text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Contrôle du NIR.
--
-- Toujours par trigger et non par contrainte CHECK : PostgreSQL joint à une
-- violation de CHECK un DETAIL « Failing row contains (…) » qui recopie la
-- ligne dans le journal du serveur. Aucun message levé ici ne cite de valeur.
-- ---------------------------------------------------------------------------
create or replace function app.guard_nir()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_nir      text := nullif(btrim(coalesce(new.nir, '')), '');
  v_body     text;
  v_expected integer;
begin
  if v_nir is null then
    new.nir := null;
    return new;
  end if;

  -- La saisie humaine est espacée par groupes ; on normalise plutôt que de
  -- refuser, sans quoi chaque fiche exigerait une ressaisie collée.
  v_nir := upper(regexp_replace(v_nir, '[\s.-]', '', 'g'));

  -- Sexe (1), année (2), mois (2), département (2, ou 2A/2B), commune et ordre
  -- (6). La clé, si elle est là, occupe les deux derniers caractères.
  if v_nir !~ '^[1-8][0-9]{4}(2[AB]|[0-9]{2})[0-9]{6}([0-9]{2})?$' then
    raise exception 'invalid NIR format'
      using errcode = '22023', hint = 'invalid_nir';
  end if;

  v_body := substring(v_nir from 1 for 13);

  if length(v_nir) = 15 then
    v_expected := app.nir_control_key(v_body);
    if v_expected is null or v_expected <> substring(v_nir from 14 for 2)::integer then
      -- Ni le numéro ni la clé attendue ne sont cités : les journaliser
      -- reviendrait à journaliser le NIR lui-même.
      raise exception 'invalid NIR control key'
        using errcode = '22023', hint = 'invalid_nir_key';
    end if;
  end if;

  new.nir := v_nir;
  return new;
end
$$;

comment on function app.guard_nir() is
  'Normalise le NIR, accepte 13 ou 15 caractères, vérifie la clé si elle est fournie. Ne cite jamais de valeur.';
