#!/usr/bin/env bash
# =============================================================================
# Veille de clôture CNDA : s'arrête — et donc prévient — dès qu'un NOUVEAU retour
# brut est copié par le veilleur de campagne (cnda_campagne.sh), ou dès que la
# relève de la BAL ne marche plus.
#
#   ./supabase/scripts/cnda_veille_retours.sh
#
# Lecture seule : aucun envoi, aucune écriture en base ni dans le dossier.
#
# Codes de sortie : 0 nouveau retour · 2 veilleur arrêté · 3 trois relèves
# échouées d'affilée · 4 transport en échec. La mise en veille du Mac n'est pas
# une panne : aucune relève n'est tentée, donc aucune ne peut échouer.
# =============================================================================
H="${CNDA_HORS_GIT:-$HOME/Developer/tsf-hors-git}"
RETOURS="${CNDA_RETOURS_DIR:-$H/cnda-retours}"
LOG="${CNDA_JOURNAL_DIR:-$H/cnda-envois}/campagne.log"

# Prévenir aussi à l'écran : la veille tourne souvent sans personne devant le terminal.
prevenir() {
  command -v osascript >/dev/null || return 0
  osascript -e "display notification \"$2\" with title \"$1\" sound name \"Glass\"" >/dev/null 2>&1 || true
}

connus="$(ls "$RETOURS" 2>/dev/null | sort)"

# Au démarrage, le veilleur de campagne peut ne pas être encore lancé (mot de passe à
# saisir) : on l'attend, sans considérer son absence comme un arrêt.
debut=$(date +%s)
while ! pgrep -f "cnda_campagne.sh --projet" >/dev/null; do
  if (( $(date +%s) - debut > 12 * 3600 )); then
    echo "VEILLEUR JAMAIS LANCÉ — 12 h d'attente"; exit 5
  fi
  sleep 20
done

while true; do
  maintenant="$(ls "$RETOURS" 2>/dev/null | sort)"
  nouveaux="$(comm -13 <(printf '%s\n' "$connus") <(printf '%s\n' "$maintenant") | sed '/^$/d')"
  if [[ -n "$nouveaux" ]]; then
    prevenir "CNDA : retour reçu" "$(printf '%s' "$nouveaux" | head -1)"
    echo "NOUVEAU RETOUR :"
    printf '  %s\n' $nouveaux
    grep -A30 "retour(s) importé(s)" "$LOG" | tail -30
    exit 0
  fi
  if ! pgrep -f "cnda_campagne.sh --projet" >/dev/null; then
    prevenir "CNDA : relève arrêtée" "Le veilleur de campagne ne tourne plus."
    echo "VEILLEUR ARRÊTÉ — dernières lignes :"; tail -5 "$LOG"; exit 2
  fi
  if (( $(grep -E '^[0-9TZ:-]+  relève (faite|en échec)' "$LOG" | tail -3 | grep -c 'en échec') >= 3 )); then
    prevenir "CNDA : relève en panne" "Trois relèves échouées d'affilée."
    echo "RELÈVE EN PANNE — trois échecs d'affilée :"; tail -8 "$LOG"; exit 3
  fi
  if tail -3 "$LOG" | grep -q "TRANSPORT EN ÉCHEC"; then
    prevenir "CNDA : transport en échec" "Voir campagne.log."
    echo "TRANSPORT EN ÉCHEC :"; tail -5 "$LOG"; exit 4
  fi
  sleep 60
done
