#!/usr/bin/env bash
# =============================================================================
# Alerte d'arrivée dans la BAL CNDA — À INSTALLER SUR LE RELAIS DE L'ÉDITEUR,
# où la boîte est hébergée : il tourne jour et nuit, le Mac non.
#
#   ALERTE=<adresse> /usr/local/bin/cnda_alerte_bal.sh
#
# LECTURE SEULE : aucun message n'est ouvert, déplacé, marqué ni supprimé ; la
# relève TSF doit continuer à les trouver, et le brut reste la preuve.
#
# Le script guette l'arrivée d'un message dans la boîte, lit son sujet et
# prévient par courriel : un sujet qui se termine par /531 ou /900 est un RSP,
# et la référence figure dans l'objet du courriel. Il ne rattache rien à un cas :
# l'import dans TSF, l'archivage et le rapprochement se font depuis le Mac, sous
# la session de l'éditeur (cnda_campagne.sh puis cnda_rapprocher.py).
#
# RYTHME. Le serveur central du CNDA traite les flux une fois par jour : les
# retours tombent le matin. Le script regarde toutes les 2 minutes dans la
# fenêtre d'arrivée (par défaut 05h-21h, heure de Paris) et toutes les 15
# minutes en dehors. FENETRE=00-24 pour surveiller au même rythme jour et nuit.
# =============================================================================
set -uo pipefail
ADRESSE="${ADRESSE:-992521013@b2.investhk.fr}"
ALERTE="${ALERTE:-}"
FENETRE="${FENETRE:-05-21}"
VIF="${VIF:-120}"
CALME="${CALME:-900}"
ETAT="${ETAT:-/var/lib/cnda_alerte_bal.etat}"
JOURNAL="${JOURNAL:-/var/log/cnda_alerte_bal.log}"
BAL="${BAL:-}"

[[ -n "$ALERTE" ]] || { echo "ALERTE=<adresse> manquante"; exit 2; }
if [[ -z "$BAL" ]]; then
  for c in "/var/vmail/${ADRESSE#*@}/${ADRESSE%@*}/Maildir" "/var/vmail/${ADRESSE%@*}/Maildir" \
           "/var/vmail/${ADRESSE#*@}/${ADRESSE%@*}" "/home/${ADRESSE%@*}/Maildir" "/var/mail/${ADRESSE%@*}"; do
    [[ -d "$c" ]] && BAL="$c" && break
  done
fi
[[ -d "$BAL" ]] || { echo "Maildir introuvable — donner BAL=/chemin/Maildir (doveadm user $ADRESSE)"; exit 1; }

note()   { printf '%s  %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "$JOURNAL"; }
cles()   { ls "$BAL"/new "$BAL"/cur 2>/dev/null | sed 's/:2,.*$//' | sort -u; }
entete() { grep -m1 -i "^$2:" "$1" 2>/dev/null | tr -d '\r' | cut -c1-200; }
envoyer() {
  if command -v mail >/dev/null; then mail -s "$1" "$ALERTE"
  elif command -v sendmail >/dev/null; then { printf 'To: %s\nSubject: %s\n\n' "$ALERTE" "$1"; cat; } | sendmail -t
  else tee -a "$JOURNAL" >/dev/null; fi
}
# Intervalle du moment : vif dans la fenêtre d'arrivée, calme en dehors.
attente() {
  local h; h=$(TZ=Europe/Paris date +%H)
  local debut="${FENETRE%-*}" fin="${FENETRE#*-}"
  if (( 10#$h >= 10#$debut && 10#$h < 10#$fin )); then echo "$VIF"; else echo "$CALME"; fi
}

mkdir -p "$(dirname "$ETAT")"
[[ -s "$ETAT" ]] || cles > "$ETAT"
note "surveillance de $BAL — alerte vers $ALERTE, fenêtre ${FENETRE}h Paris (${VIF}s), sinon ${CALME}s"

while true; do
  sleep "$(attente)"
  maintenant="$(cles)"
  nouveaux="$(comm -13 "$ETAT" <(printf '%s\n' "$maintenant") | sed '/^$/d')"
  [[ -z "$nouveaux" ]] && continue

  corps=""; rsp=0; autres=0; refs=""
  while read -r cle; do
    [[ -n "$cle" ]] || continue
    f="$(find "$BAL"/new "$BAL"/cur -name "${cle}*" -type f 2>/dev/null | head -1)"
    [[ -n "$f" ]] || continue
    sujet="$(entete "$f" Subject)"
    case "$sujet" in
      *531*) rsp=$((rsp+1)); refs="$refs 531" ;;
      *900*) rsp=$((rsp+1)); refs="$refs 900" ;;
      *)     autres=$((autres+1)) ;;
    esac
    corps+="$(printf 'reçu %s\n   %s\n   %s\n   %s\n   %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      "$(entete "$f" Date)" "$(entete "$f" From)" "$sujet" "$(entete "$f" Content-Description)")"$'\n\n'
  done <<< "$nouveaux"

  if [[ -n "$corps" ]]; then
    if (( rsp > 0 )); then
      sujet="CNDA : RSP recu —$(printf '%s' "$refs" | tr ' ' '\n' | sort -u | tr '\n' ' ')"
      corps+=$'Importer dans TSF depuis le Mac : cnda_campagne.sh (releve), puis cnda_rapprocher.py.\n'
    else
      sujet="CNDA : $autres message(s) dans la BAL"
    fi
    note "$sujet"
    printf '%s' "$corps" | tee -a "$JOURNAL" | envoyer "$sujet"
  fi
  printf '%s\n' "$maintenant" > "$ETAT"
done
