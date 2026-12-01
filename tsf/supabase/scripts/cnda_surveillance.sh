#!/usr/bin/env bash
# =============================================================================
# Surveillance des retours CNDA : veille, rapprochement, alerte par courriel.
#
#   ALERTE=<adresse> ./supabase/scripts/cnda_surveillance.sh
#
# Boucle : attendre un retour (cnda_veille_retours.sh), le rapprocher de son cas,
# de sa facture et de son lot (cnda_rapprocher.py), envoyer le récapitulatif par
# courriel, puis se remettre en attente. Un arrêt de la relève, trois relèves
# échouées d'affilée ou un transport tombé sont eux aussi signalés, et arrêtent
# la surveillance.
#
# LE COURRIEL part par le relais de l'éditeur, en SSH (le Mac n'a pas de serveur
# de courrier) : aucun mot de passe n'est manipulé, seule la clé publique déjà
# installée sur le relais sert. Sans ALERTE, le récapitulatif reste à l'écran.
#
# Rien n'est envoyé au CNDA, aucun lot ne repart, la base n'est lue qu'en lecture.
# =============================================================================
set -uo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALERTE="${ALERTE:-}"
RELAIS="${CNDA_RELAIS_SSH:-root@163.172.168.37}"
CLE="${CNDA_RELAIS_CLE:-$HOME/.ssh/hk_invest_transport}"

note() { printf '%s  %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }

# courriel <sujet> — le corps arrive sur l'entrée standard.
courriel() {
  if [[ -z "$ALERTE" ]]; then
    note "pas d'adresse d'alerte (ALERTE=<adresse>) : récapitulatif à l'écran seulement"
    return 0
  fi
  if ssh -i "$CLE" -o BatchMode=yes -o ConnectTimeout=20 "$RELAIS" \
       "mail -s $(printf '%q' "$1") $(printf '%q' "$ALERTE")"; then
    note "courriel envoyé à $ALERTE — $1"
  else
    note "COURRIEL NON ENVOYÉ (relais injoignable) — le récapitulatif reste ci-dessus"
  fi
}

note "surveillance démarrée — alerte : ${ALERTE:-aucune}"
while true; do
  "$ICI/cnda_veille_retours.sh"
  code=$?
  if (( code == 0 )); then
    note "retour reçu — rapprochement"
    rapport="$(python3 "$ICI/cnda_rapprocher.py" 2>&1)"
    printf '%s\n' "$rapport"
    recus="$(printf '%s\n' "$rapport" | sed -n 's/^RSP 531 rattachés : \([0-9]*\)\/24.*/\1/p' | tail -1)"
    if [[ "${recus:-0}" == "24" ]]; then
      sujet="CNDA : les 24 RSP sont recus — dossier a finaliser"
    elif printf '%s\n' "$rapport" | grep -q "900"; then
      sujet="CNDA : RSP 900 recu — cas a corriger"
    else
      sujet="CNDA : retour recu (${recus:-0}/24 RSP de paiement)"
    fi
    printf '%s\n' "$rapport" | courriel "$sujet"
    continue
  fi
  case $code in
    2) motif="la relève de la BAL s'est arrêtée" ;;
    3) motif="trois relèves ont échoué d'affilée" ;;
    4) motif="le transport est tombé" ;;
    5) motif="la relève n'a jamais été lancée" ;;
    *) motif="arrêt inattendu (code $code)" ;;
  esac
  note "SURVEILLANCE INTERROMPUE : $motif"
  printf 'La surveillance des retours CNDA s%s'"'"'est arrêtée : %s.\nÀ relancer sur le Mac.\n' "" "$motif" \
    | courriel "CNDA : surveillance interrompue"
  exit $code
done
