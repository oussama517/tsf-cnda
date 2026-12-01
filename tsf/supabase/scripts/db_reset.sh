#!/usr/bin/env bash
# =============================================================================
# Équivalent local de `supabase db reset`, pour une machine sans Docker.
#
# Recrée une base de développement à partir du shim d'authentification, des
# migrations versionnées et du seed, puis pose le mot de passe du compte de
# démonstration.
#
#   TSF_DEMO_PASSWORD='...' ./supabase/scripts/db_reset.sh
#
# Le mot de passe n'est jamais écrit dans le dépôt : il vient de
# l'environnement. Voir supabase/README.md.
# =============================================================================
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

DB="${TSF_DB:-tsf_supabase_dev}"

if [[ -z "${TSF_DEMO_PASSWORD:-}" ]]; then
  cat >&2 <<'MSG'
ERREUR : la variable d'environnement TSF_DEMO_PASSWORD n'est pas définie.

Elle porte le mot de passe du compte de démonstration du simulateur. Il n'est
volontairement écrit nulle part dans le dépôt.

  TSF_DEMO_PASSWORD='...' ./supabase/scripts/db_reset.sh
MSG
  exit 1
fi

echo "== Réinitialisation de $DB =="
recreate_db "$DB"
apply_schema "$DB"

echo "  seed"
run_sql "$DB" "$SUPABASE_DIR/seed.sql"

echo "  mot de passe du compte de démonstration"
run_sql "$DB" "$SUPABASE_DIR/local/10_demo_password.sql" -v demo_password="$TSF_DEMO_PASSWORD"

echo "== $DB est prête =="
psql --quiet --no-psqlrc -d "$DB" -c \
  "select * from public.companies;" \
  -c "select 'compte' as objet, email from auth.users;"
