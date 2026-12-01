#!/usr/bin/env bash
# =============================================================================
# Tableau de bord de la campagne CNDA, en direct — lecture seule, fichiers
# locaux seulement : suivi du dossier, file du veilleur, journal de campagne.
#
#   ./supabase/scripts/cnda_tableau.sh [intervalle en secondes, 5 par défaut]
#
# Rien n'est envoyé, rien n'est écrit. Ctrl-C pour fermer.
# =============================================================================
set -uo pipefail

INTERVALLE="${1:-5}"
HORS_GIT="${CNDA_HORS_GIT:-$HOME/Developer/tsf-hors-git}"
SUIVI="$HORS_GIT/dossier-preexamen-cnda/SUIVI.md"
FILE="$HORS_GIT/cnda-envois/file_envoi.txt"
ETATS="$HORS_GIT/cnda-envois/campagne"
LOG="$HORS_GIT/cnda-envois/campagne.log"
RETOURS="$HORS_GIT/cnda-retours"

while true; do
  clear
  printf 'CAMPAGNE CNDA — TSF 1.0 / TAXIS CNDA — %s (heure locale)\n' "$(date '+%d/%m/%Y %H:%M:%S')"
  printf '%s\n\n' "──────────────────────────────────────────────────────────────────────────────"

  echo "CAS DU PLAN"
  SUIVI="$SUIVI" python3 - <<'PY'
import os, re
try:
    lignes = open(os.environ["SUIVI"], encoding="utf-8").read().splitlines()
except FileNotFoundError:
    print("   (SUIVI.md introuvable)"); raise SystemExit
print(f"   {'Cas':9} {'Facture':11} {'Lot':13} {'RSP':10} Statut")
for l in lignes:
    if not l.startswith("| ") or l.startswith("| Cas ") or l.startswith("|---"):
        continue
    c = [x.strip() for x in l.strip("|").split("|")]
    if len(c) < 9:
        continue
    print(f"   {c[0][:9]:9} {c[1][:11]:11} {c[2][:13]:13} {c[7][:10]:10} {c[8][:70]}")
PY

  echo
  echo "FILE DU VEILLEUR"
  if grep -qv '^\s*#' "$FILE" 2>/dev/null && grep -v '^\s*#' "$FILE" | grep -q .; then
    while read -r cas lot sha facture _; do
      [[ -z "${cas:-}" || "$cas" == \#* ]] && continue
      etat="en attente d'envoi"
      [[ -e "$ETATS/$lot.fait" ]] && etat="$(cat "$ETATS/$lot.fait")"
      printf '   cas %-6s %-13s %s\n' "$cas" "$lot" "$etat"
    done < "$FILE"
  else
    echo "   (vide)"
  fi

  echo
  printf 'RETOURS COPIÉS EN LOCAL : %s\n' "$(ls "$RETOURS" 2>/dev/null | wc -l | tr -d ' ')"
  echo
  echo "DERNIÈRES LIGNES DU VEILLEUR"
  if [[ -e "$LOG" ]]; then
    grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T' "$LOG" | tail -8 | sed 's/^/   /'
  else
    echo "   (veilleur pas encore démarré)"
  fi
  sleep "$INTERVALLE"
done
