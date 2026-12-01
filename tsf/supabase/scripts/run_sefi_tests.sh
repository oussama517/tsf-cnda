#!/usr/bin/env bash
# =============================================================================
# Éprouve le module SEFi, hors ligne et sans rien attendre du GIE.
#
# Il n'y a ici ni réseau, ni carte, ni certificat : le module ne sait que
# construire des messages et refuser ce qu'il ne peut pas faire, et c'est
# exactement ce qui se teste.
#
# Le test le plus important n'est pas un test de comportement — c'est
# `isolation.test.ts`, qui vérifie qu'il n'existe AUCUN chemin entre le module
# SEFi et la chaîne B2 gelée. Un couplage nouveau passerait inaperçu de tous les
# autres.
#
# Séparé de `run_transport_tests.sh` volontairement : les deux voies ne
# partagent ni code, ni fixtures, ni outillage.
# =============================================================================

set -euo pipefail

SUPABASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v node >/dev/null 2>&1 || {
  echo "REFUS : node est requis pour éprouver le module SEFi." >&2
  exit 1
}

echo "== Tests du module SEFi =="
node --test "$SUPABASE_DIR"/functions/sefi/tests/*.test.ts

echo
echo "== TESTS SEFI PASSÉS =="
