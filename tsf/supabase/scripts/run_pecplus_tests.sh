#!/usr/bin/env bash
# =============================================================================
# Éprouve le module PEC+, hors ligne.
#
# Aucun réseau : le transport HTTP est injecté par les tests. Aucun compte non
# plus — le mot de passe employé est une chaîne de laboratoire, et l'un des
# tests vérifie précisément qu'il ne ressort nulle part.
#
# LE TEST QUI COMPTE VRAIMENT
#
# `officiel.test.ts` confronte notre requête aux EXEMPLES OFFICIELS du GIE, et
# fait relire par nos analyseurs les cinq réponses officielles. Ces fichiers ne
# sont pas dans le dépôt : le corpus PEC+ porte la mention « ne peut être
# diffusé sans l'autorisation d'une personne habilitée au GIE SESAM-Vitale ».
#
# Pour les employer, désignez le dossier :
#
#   TSF_PEC_EXEMPLES=".../Exemples_ServicePECB2_EXP_4.0.1_v2" \
#     ./supabase/scripts/run_pecplus_tests.sh
#
# Sans cette variable, ce test se déclare ignoré et les autres tournent.
# =============================================================================

set -euo pipefail

SUPABASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v node >/dev/null 2>&1 || {
  echo "REFUS : node est requis pour éprouver le module PEC+." >&2
  exit 1
}

echo "== Tests du module PEC+ =="
if [[ -n "${TSF_PEC_EXEMPLES:-}" ]]; then
  echo "  exemples officiels : ${TSF_PEC_EXEMPLES}"
else
  echo "  exemples officiels : absents (TSF_PEC_EXEMPLES non défini)"
fi
node --test "$SUPABASE_DIR"/functions/pecplus/tests/*.test.ts

echo
echo "== TESTS PEC+ PASSÉS =="
