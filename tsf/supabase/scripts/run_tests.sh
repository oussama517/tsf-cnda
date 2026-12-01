#!/usr/bin/env bash
# =============================================================================
# Tests backend : applique le schéma sur une base jetable, puis exécute chaque
# fichier de supabase/tests. Un ASSERT en échec interrompt psql, qui interrompt
# ce script : le code de sortie est fiable pour la CI.
#
#   ./supabase/scripts/run_tests.sh
#
# Aucun mot de passe n'est nécessaire : les tests n'authentifient personne, ils
# simulent la session PostgREST via request.jwt.claims, exactement comme le fait
# Supabase en production.
# =============================================================================
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

DB="${TSF_TEST_DB:-tsf_supabase_test_run}"
# Les migrations sont idempotentes : leurs NOTICE « does not exist, skipping »
# sont attendus et masquent la sortie utile des tests.
export PGOPTIONS='-c client_min_messages=warning'
KEEP="${TSF_KEEP_TEST_DB:-0}"

cleanup() {
  if using_external_db; then
    return 0
  fi
  if [[ "$KEEP" != "1" ]]; then
    dropdb --if-exists "$DB" 2>/dev/null || true
  else
    echo "Base de test conservée : $DB"
  fi
}
trap cleanup EXIT

echo "== Préparation de $DB =="
recreate_db "$DB"
if using_external_db; then
  # `supabase db reset` a déjà appliqué migrations et seed : les réappliquer
  # serait redondant, et les migrations resteraient de toute façon idempotentes.
  echo "  migrations et seed déjà appliqués par supabase db reset"

  # Les dates du seed sont calculées au moment où il s'applique. Sur une base
  # persistante, elles se périment dès le lendemain et le tableau de bord ne
  # vaut plus 8 / 3 / 5 / 1. Sans ce contrôle, le test 05 échoue sur une
  # assertion qui n'explique pas la cause réelle.
  echo "  contrôle de fraîcheur du jeu de démonstration"
  if ! psql -v ON_ERROR_STOP=1 --quiet --no-psqlrc -t -d "$TSF_DB_URL" <<'SQL'
do $$
declare
  v_anchor date;
  v_today  date;
begin
  -- Ancre sur un transport nommément désigné du jeu documenté, et non sur le
  -- plus ancien : la facture réservée aux tests d'intégration porte des
  -- transports volontairement antérieurs de trente jours.
  select (j.scheduled_at at time zone c.timezone)::date,
         (now() at time zone c.timezone)::date
    into v_anchor, v_today
  from public.transport_jobs j
  join public.companies c on c.id = j.company_id
  where j.id = '50000000-0000-0000-0000-000000000001';

  if v_anchor is not null and v_anchor <> v_today then
    raise exception
      'Jeu de démonstration ancré sur % alors qu''on est le % (décalage de % jour(s)).',
      v_anchor, v_today, v_today - v_anchor;
  end if;
end
$$;
SQL
  then
    cat >&2 <<'MSG'

ÉCHEC : le jeu de démonstration n'est plus ancré sur aujourd'hui.

Les dates du seed sont figées à sa date d'application ; le tableau de bord ne
vaut donc plus 8 / 3 / 5 / 1. Réancrer sans rien détruire :

  psql -d "$TSF_DB_URL" -f supabase/local/20_reanchor_demo_dates.sql

ou tout réappliquer, ce qui efface les autres données locales :

  supabase db reset
MSG
    exit 1
  fi
else
  apply_schema "$DB"
  run_sql "$DB" "$SUPABASE_DIR/seed.sql"
fi
run_sql "$DB" "$SUPABASE_DIR/tests/00_helpers.sql"
run_sql "$DB" "$SUPABASE_DIR/tests/fixtures.sql"

echo
echo "== Tests =="
for test_file in "$SUPABASE_DIR"/tests/[0-9][0-9]_*.sql; do
  case "$(basename "$test_file")" in
    00_helpers.sql) continue ;;
  esac
  run_sql "$DB" "$test_file"
done

echo
echo "== Contrôle : aucun secret dans supabase/ =="
# Le mot de passe de démonstration n'a pas à figurer dans le dépôt, pas plus
# qu'une clé service_role ou un JWT.
#
# Les motifs vivent dans un fichier à part, exclu de la recherche : sinon la
# liste des motifs se détecterait elle-même. Ce fichier ne contient que des
# expressions régulières, jamais de valeur réelle.
if grep -rInE -f "$SUPABASE_DIR/tests/secret_patterns.txt" \
     --exclude=secret_patterns.txt "$SUPABASE_DIR" ; then
  echo "ÉCHEC : un secret potentiel a été trouvé dans supabase/." >&2
  exit 1
fi
echo "  ok — aucun secret détecté"

# ---------------------------------------------------------------------------
# La couche de transport, quand la machine sait l'éprouver.
#
# Le chiffrement se teste hors ligne, mais il demande `node` et `openssl`. Sur
# une machine qui ne les a pas, on le dit au lieu d'échouer : la suite SQL n'a
# pas à dépendre d'outils qu'elle n'emploie pas. Sur une machine qui les a, on
# les lance — une suite qu'on oublie de faire tourner est une suite qui pourrit.
# ---------------------------------------------------------------------------
echo
if command -v node >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1; then
  "$SUPABASE_DIR/scripts/run_transport_tests.sh"
else
  echo "== Transport : ignoré =="
  echo "  node et openssl sont requis pour éprouver le chiffrement hors ligne."
fi

# ---------------------------------------------------------------------------
# Le module SEFi, qui ne partage rien avec ce qui précède.
#
# Il n'a pas besoin d'openssl : il ne chiffre rien. Le lancer séparément est
# voulu — les deux voies sont indépendantes jusque dans leur outillage.
# ---------------------------------------------------------------------------
echo
if command -v node >/dev/null 2>&1; then
  "$SUPABASE_DIR/scripts/run_sefi_tests.sh"
else
  echo "== SEFi : ignoré =="
  echo "  node est requis pour éprouver le module SEFi."
fi

# ---------------------------------------------------------------------------
# PEC+, troisième module et troisième outillage.
#
# Séparé lui aussi : les trois voies ne partagent ni code, ni fixtures, ni
# lanceur. TSF_PEC_EXEMPLES, si elle est définie, active la confrontation aux
# exemples officiels du GIE.
# ---------------------------------------------------------------------------
echo
if command -v node >/dev/null 2>&1; then
  "$SUPABASE_DIR/scripts/run_pecplus_tests.sh"
else
  echo "== PEC+ : ignoré =="
  echo "  node est requis pour éprouver le module PEC+."
fi

echo
echo "== TOUS LES TESTS SONT PASSÉS =="
