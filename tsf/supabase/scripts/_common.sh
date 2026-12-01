#!/usr/bin/env bash
# Fonctions partagées par db_reset.sh et run_tests.sh.

set -euo pipefail

SUPABASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Garde-fou. La machine héberge d'autres bases du même projet
# (`tsf_dev`, `tsf_test`, `transport_sanitaire`) qui appartiennent à des
# implémentations antérieures. On refuse de détruire quoi que ce soit dont le
# nom ne commence pas par `tsf_supabase_`.
require_safe_db_name() {
  local name="$1"
  case "$name" in
    tsf_supabase_*) : ;;
    *)
      echo "REFUS : « $name » n'est pas préfixé par « tsf_supabase_ »." >&2
      echo "Ce script ne détruit que ses propres bases." >&2
      exit 1
      ;;
  esac
}

# Deux cibles possibles :
#   * par défaut, une base jetable du PostgreSQL local (mode shim, sans Docker) ;
#   * si TSF_DB_URL est fournie, la base d'une stack Supabase déjà démarrée.
#     On ne crée ni ne détruit alors quoi que ce soit : elle ne nous appartient
#     pas, c'est `supabase db reset` qui la gouverne.
using_external_db() {
  [[ -n "${TSF_DB_URL:-}" ]]
}

recreate_db() {
  local name="$1"
  if using_external_db; then
    echo "  base externe : ${TSF_DB_URL%%\?*}"
    return 0
  fi
  require_safe_db_name "$name"
  dropdb --if-exists "$name"
  createdb "$name"
}

# `psql` en mode strict : la moindre erreur interrompt le script.
run_sql() {
  local db="$1" file="$2"
  shift 2
  local target="$db"
  if using_external_db; then
    target="$TSF_DB_URL"
  fi
  psql -v ON_ERROR_STOP=1 --quiet --no-psqlrc -d "$target" -f "$file" "$@"
}

apply_schema() {
  local db="$1"
  # Les shims reconstituent `auth` et `storage` sur un PostgreSQL nu. Sur une
  # vraie stack Supabase, GoTrue et le service de stockage fournissent déjà ces
  # schémas et les shims entreraient en conflit : on ne les applique jamais
  # dans ce mode.
  if ! using_external_db; then
    run_sql "$db" "$SUPABASE_DIR/local/00_auth_shim.sql"
    run_sql "$db" "$SUPABASE_DIR/local/01_storage_shim.sql"
  fi
  # Une transaction par fichier, comme `supabase db push` : ce que PostgreSQL
  # refuse dans une transaction (employer une valeur d'énumération qu'on vient
  # d'ajouter, par exemple) doit échouer ici plutôt qu'au déploiement.
  local migration
  for migration in "$SUPABASE_DIR"/migrations/*.sql; do
    echo "  migration $(basename "$migration")"
    run_sql "$db" "$migration" --single-transaction
  done
}
