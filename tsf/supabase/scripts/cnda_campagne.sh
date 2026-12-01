#!/usr/bin/env bash
# =============================================================================
# Veilleur de campagne CNDA : UNE connexion, puis envoi des lots mis en file,
# consignation au dossier, et relève de la BAL à intervalles réguliers.
#
#   ./supabase/scripts/cnda_campagne.sh --projet <réf.> --societe "TAXIS CNDA" \
#       --destination <BAL AMO> --expediteur <BAL émettrice> --agrement TESTCNDA0100 \
#       --releve-depuis <instant ISO UTC> [--email <compte>] [--intervalle 30]
#
# LA FILE D'ATTENTE (~/Developer/tsf-hors-git/cnda-envois/file_envoi.txt, ou
# $CNDA_FILE_ENVOI) porte une ligne par lot dont l'aperçu a été vérifié :
#
#     CAS LOT EMPREINTE FACTURE        ex. : 05 LOT-2026-005 <sha256> F-2026-005
#
# Rien ne part qui n'y figure pas, et rien ne part deux fois : chaque lot passe
# par cnda_envoi.sh — mêmes contrôles, même journal local qui verrouille tout
# lot déjà tenté, même refus d'un lot déjà transmis. Le veilleur ne fait que
# lui transmettre la session, par l'environnement.
#
# APRÈS UN ENVOI : 200 et consigné → report au plan de travail et au suivi,
# fichier B2 versé au dossier. 500 → NE PAS REJOUER, et l'on continue. Refus
# avant remise (422, contrôle, lot déjà transmis) → rien n'est parti, et l'on
# continue. 502 → le transport est tombé : le veilleur S'ARRÊTE.
#
# Le mot de passe se saisit une fois, sans écho ; la session se renouvelle
# toute seule avant l'expiration du jeton. Ctrl-C arrête le veilleur.
# =============================================================================
set -uo pipefail

ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ICI/_campagne_session.sh"
usage() { sed -n '2,8p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" SOCIETE="" DESTINATION="" EXPEDITEUR="" AGREMENT="" RELEVE_DEPUIS="" INTERVALLE=30
CAMPAGNE_COMPTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet)        PROJET="$2";          shift 2 ;;
    --societe)       SOCIETE="$2";         shift 2 ;;
    --destination)   DESTINATION="$2";     shift 2 ;;
    --expediteur)    EXPEDITEUR="$2";      shift 2 ;;
    --agrement)      AGREMENT="$2";        shift 2 ;;
    --releve-depuis) RELEVE_DEPUIS="$2";   shift 2 ;;
    --email)         CAMPAGNE_COMPTE="$2"; shift 2 ;;
    --intervalle)    INTERVALLE="$2";      shift 2 ;;
    *) usage ;;
  esac
done
for requis in PROJET SOCIETE DESTINATION EXPEDITEUR AGREMENT RELEVE_DEPUIS; do
  [[ -n "${!requis}" ]] || usage
done

HORS_GIT="${CNDA_HORS_GIT:-$HOME/Developer/tsf-hors-git}"
FILE="${CNDA_FILE_ENVOI:-$HORS_GIT/cnda-envois/file_envoi.txt}"
JOURNAUX="${CNDA_JOURNAL_DIR:-$HORS_GIT/cnda-envois}"
ETATS="$JOURNAUX/campagne"
LOG="$JOURNAUX/campagne.log"
ARCHIVE="${CNDA_RETOURS_DIR:-$HORS_GIT/cnda-retours}"
SCRIPTS="${CNDA_SCRIPTS_DIR:-$ICI}"
RELEVE_S=$(( 10 * 60 ))
RENOUVELLEMENT_S=$(( 40 * 60 ))
mkdir -p "$ETATS"
touch "$FILE"

note() { printf '%s  %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "$LOG"; }
marquer() { printf '%s\n' "$2" > "$ETATS/$1.fait"; note "$1 : $2"; }

preparer_session "$PROJET"
connecter
export CAMPAGNE_JETON="$JETON"
SESSION_DEPUIS=$(date +%s)
DERNIERE_RELEVE=0
RENOUVELLEMENT_NOTE=0
note "veilleur démarré — file ${FILE}, relève toutes les $(( RELEVE_S / 60 )) min depuis ${RELEVE_DEPUIS}"

traiter() {
  local cas="$1" lot="$2" sha="$3" facture="$4" journal code
  if compgen -G "$JOURNAUX/*_${lot}.log" >/dev/null; then
    marquer "$lot" "déjà tenté hors du veilleur : rien ne repart (voir le journal local)"
    return
  fi
  note "cas ${cas} — ${lot} : contrôles puis envoi"
  "$SCRIPTS/cnda_envoi.sh" --projet "$PROJET" --lot "$lot" --societe "$SOCIETE" \
    --destination "$DESTINATION" --expediteur "$EXPEDITEUR" --agrement "$AGREMENT" \
    --sha256 "$sha" >>"$LOG" 2>&1
  code=$?
  journal="$(compgen -G "$JOURNAUX/*_${lot}.log" | head -1)"
  if [[ -z "$journal" ]]; then
    marquer "$lot" "REFUSÉ AVANT ENVOI, rien n'est parti (code ${code}) — détail dans campagne.log"
    return
  fi

  # Le journal local porte l'heure de la demande, le code HTTP et le reçu brut.
  local analyse
  analyse="$(JOURNAL="$journal" python3 - <<'PY'
import json, os, re
t = open(os.environ["JOURNAL"], encoding="utf-8").read()
debut = re.search(r"/send demandé à (\S+) UTC", t)
http = re.findall(r"— HTTP (\d+)", t)
corps = t.split("\n", 2)[2] if t.count("\n") >= 2 else ""
try:
    r = json.loads(corps)
except Exception:
    r = {}
file = re.search(r"queued as (\S+)", r.get("remoteMessageId") or "")
print(http[-1] if http else "?", debut.group(1) if debut else "?", r.get("identifiantFichier") or "?",
      "oui" if r.get("consigne") else "non", file.group(1) if file else "?")
PY
)"
  local http envoi_a id consigne file_relais
  read -r http envoi_a id consigne file_relais <<<"$analyse"
  case "$http" in
    200)
      if [[ "$consigne" != "oui" ]]; then
        marquer "$lot" "NE PAS REJOUER — accepté par le relais, consignation non confirmée"
        return
      fi
      python3 "$SCRIPTS/cnda_suivi_cas.py" --cas "$cas" --facture "$facture" --lot "$lot" \
        --id "$id" --envoi "$envoi_a" --file "$file_relais" >>"$LOG" 2>&1 \
        || note "$lot : report au plan de travail et au suivi À REPRENDRE"
      "$SCRIPTS/cnda_dossier_cas.sh" --projet "$PROJET" --cas "$cas" --lot "$lot" \
        --societe "$SOCIETE" >>"$LOG" 2>&1 \
        || note "$lot : versement du fichier B2 au dossier À REPRENDRE"
      marquer "$lot" "ENVOYÉ le ${envoi_a}, relais 250 (file ${file_relais}), consigné, identifiant ${id}"
      ;;
    500)
      marquer "$lot" "NE PAS REJOUER — remise possible, consignation en échec (HTTP 500)"
      ;;
    502)
      marquer "$lot" "TRANSPORT EN ÉCHEC (HTTP 502) — veilleur arrêté"
      exit 3
      ;;
    *)
      marquer "$lot" "REFUSÉ PAR LA FONCTION (HTTP ${http}), rien n'est parti"
      ;;
  esac
}

while true; do
  maintenant=$(date +%s)
  if (( maintenant - SESSION_DEPUIS > RENOUVELLEMENT_S )); then
    # Réseau tombé : la session en cours reste, nouvel essai au tour suivant ;
    # le veilleur ne s'arrête que sur un refus du renouvellement.
    if renouveler; then
      export CAMPAGNE_JETON="$JETON"
      SESSION_DEPUIS=$maintenant
      note "session renouvelée"
    elif (( maintenant - RENOUVELLEMENT_NOTE >= RELEVE_S )); then
      note "renouvellement de session impossible (serveur injoignable) — nouvel essai toutes les ${INTERVALLE} s"
      RENOUVELLEMENT_NOTE=$maintenant
    fi
  fi

  while read -r cas lot sha facture _; do
    [[ -z "${cas:-}" || "$cas" == \#* ]] && continue
    [[ -e "$ETATS/$lot.fait" ]] && continue
    if [[ ! "$sha" =~ ^[0-9a-f]{64}$ || -z "${facture:-}" ]]; then
      marquer "$lot" "ligne de file mal formée : ignorée, rien n'est parti"
      continue
    fi
    traiter "$cas" "$lot" "$sha" "$facture"
  done < "$FILE"

  if (( maintenant - DERNIERE_RELEVE >= RELEVE_S )); then
    ( relever_et_archiver "$RELEVE_DEPUIS" "$ARCHIVE" ) >>"$LOG" 2>&1 \
      && note "relève faite (détail dans campagne.log)" \
      || note "relève en échec — nouvel essai au prochain tour"
    DERNIERE_RELEVE=$maintenant
  fi
  sleep "$INTERVALLE"
done
