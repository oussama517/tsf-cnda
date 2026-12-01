#!/usr/bin/env bash
# =============================================================================
# Pose le mot de passe des comptes de seed sur la pile Supabase locale.
#
# POURQUOI CE SCRIPT PLUTÔT QU'UNE LIGNE DE README
#
# La ligne du README a fait perdre du temps deux fois de suite, pour deux
# raisons distinctes et toutes deux invisibles à la lecture :
#
#   1. `supabase status -o env` entoure ses valeurs de GUILLEMETS. Un
#      `cut -d= -f2-` les conserve, et psql prend alors « "postgresql://…" »
#      pour un NOM DE BASE : « database ""postgresql://…"" does not exist ».
#
#   2. `TSF_DEMO_PASSWORD=… psql … "$TSF_DEMO_PASSWORD"` sur UNE SEULE LIGNE ne
#      marche pas. Le préfixe ne vaut que pour le processus lancé, alors que la
#      variable est développée par le shell AVANT de le lancer : psql reçoit une
#      chaîne vide, et le script SQL refuse un mot de passe vide.
#
# Un script n'a ni l'un ni l'autre problème : il lit la variable dans son
# propre environnement, et cite l'URL correctement.
#
#   TSF_DEMO_PASSWORD='...' ./supabase/scripts/set_demo_password.sh
#
# Sur une base autre que la pile locale, fournir TSF_DB_URL :
#
#   TSF_DEMO_PASSWORD='...' TSF_DB_URL='postgresql://…' ./supabase/scripts/set_demo_password.sh
# =============================================================================
set -euo pipefail

SUPABASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -z "${TSF_DEMO_PASSWORD:-}" ]]; then
  cat >&2 <<'MSG'
ERREUR : la variable d'environnement TSF_DEMO_PASSWORD n'est pas définie.

Elle porte le mot de passe des comptes de seed. Il n'est volontairement écrit
nulle part dans le dépôt.

  TSF_DEMO_PASSWORD='...' ./supabase/scripts/set_demo_password.sh
MSG
  exit 1
fi

# L'URL vient de la CLI quand elle n'est pas fournie. Les guillemets que
# `supabase status` ajoute sont retirés ici, une fois pour toutes.
DB_URL="${TSF_DB_URL:-}"
if [[ -z "$DB_URL" ]]; then
  if ! command -v supabase >/dev/null 2>&1; then
    echo "ERREUR : la CLI Supabase est introuvable, et TSF_DB_URL n'est pas fournie." >&2
    exit 1
  fi
  DB_URL="$(supabase status -o env 2>/dev/null | grep '^DB_URL=' | cut -d= -f2- | tr -d '"')"
fi

if [[ -z "$DB_URL" ]]; then
  cat >&2 <<'MSG'
ERREUR : impossible de déterminer l'URL de la base.

La pile est-elle démarrée ? `supabase start` doit avoir abouti, et Docker
(ou Colima) tourner.
MSG
  exit 1
fi

# L'URL peut porter le mot de passe de la base : on n'affiche que l'hôte.
echo "== Pose du mot de passe sur ${DB_URL%%\?*}" | sed -E 's#://[^@]*@#://***@#'

psql -v ON_ERROR_STOP=1 --quiet --no-psqlrc -d "$DB_URL" \
  -v demo_password="$TSF_DEMO_PASSWORD" \
  -f "$SUPABASE_DIR/local/10_demo_password.sql"
