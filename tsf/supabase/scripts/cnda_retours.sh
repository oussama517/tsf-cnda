#!/usr/bin/env bash
# =============================================================================
# Retours d'un lot CNDA : aperçu de la BAL, reconstitution de l'envoi s'il est
# resté sans trace, import des retours, copie locale du brut, état final.
#
#   ./supabase/scripts/cnda_retours.sh --projet <réf.> --lot LOT-2026-001 \
#       --societe "TAXIS CNDA" --depuis 2026-09-18T07:34:00Z [--email <compte>]
#
# LA BAL EST PARTAGÉE avec la campagne GIE. Tout ce qui précède `--depuis` est
# laissé dans la boîte, sans être importé : l'arriéré GIE ne vient pas se
# rattacher aux lots de la recette CNDA. La relève ne supprime rien.
#
# L'ORDRE COMPTE. Un retour importé est figé : il se rattache à son lot au
# moment de l'import, par le sujet de l'aller qu'il cite, ou jamais. Si l'envoi
# n'est pas consigné en base, il est d'abord reconstitué à partir des retours
# qui citent son sujet ; tant qu'il ne l'est pas, RIEN n'est importé.
#
# Un seul mot de passe, lu sans écho, pour toute la séquence. Aucun envoi.
# =============================================================================
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,7p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" LOT="" SOCIETE_ATTENDUE="" DEPUIS=""
CAMPAGNE_COMPTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet)  PROJET="$2";           shift 2 ;;
    --lot)     LOT="$2";              shift 2 ;;
    --societe) SOCIETE_ATTENDUE="$2"; shift 2 ;;
    --depuis)  DEPUIS="$2";           shift 2 ;;
    --email)   CAMPAGNE_COMPTE="$2";  shift 2 ;;
    *) usage ;;
  esac
done
for requis in PROJET LOT SOCIETE_ATTENDUE DEPUIS; do
  [[ -n "${!requis}" ]] || usage
done
ARCHIVE="${CNDA_RETOURS_DIR:-$HOME/Developer/tsf-hors-git/cnda-retours}"

preparer_session "$PROJET"
connecter

echo "== Lot ${LOT}"
LIGNE="$(lire "lecture du lot" GET "${URL}/rest/v1/transmission_batches?select=id,number,status,sent_at,companies(name,siret)&number=eq.${LOT}")"
LOT_INFO="$(LIGNE="$LIGNE" SOCIETE_ATTENDUE="$SOCIETE_ATTENDUE" python3 - 2>&1 <<'PY'
import json, os, sys
lots = json.loads(os.environ["LIGNE"])
if len(lots) != 1:
    sys.exit(f"{len(lots)} lot(s) de ce numéro pour cet utilisateur : il en faut exactement un")
lot = lots[0]
societe = (lot.get("companies") or {}).get("name", "")
if societe != os.environ["SOCIETE_ATTENDUE"]:
    sys.exit(f"le lot appartient à « {societe} », pas à « {os.environ['SOCIETE_ATTENDUE']} »")
print(lot["id"], "consigne" if lot["sent_at"] else "non-consigne")
PY
)" || echec "$LOT_INFO"
read -r BATCH ETAT_ENVOI <<<"$LOT_INFO"
echo "   société ${SOCIETE_ATTENDUE}, envoi $([[ "$ETAT_ENVOI" == consigne ]] && echo consigné || echo "NON consigné") en base"

echo "== Aperçu de la BAL depuis ${DEPUIS} (rien n'est importé)"
APERCU="$(lire "aperçu de la BAL" POST "${FONCTION}/poll" "$(DEPUIS="$DEPUIS" python3 -c '
import json, os; print(json.dumps({"depuis": os.environ["DEPUIS"], "apercu": True}))')")"
APERCU="$APERCU" python3 - <<'PY'
import json, os
d = json.loads(os.environ["APERCU"])
print(f"   {d['releves']} message(s) retenu(s), {len(d.get('ecartes', []))} laissé(s) dans la BAL (antérieurs ou non datés)")
for m in d["messages"]:
    print(f"   · {m['date']}  de {m['de']}")
    print(f"       sujet            {m['sujet']}")
    if m["enReponseA"]:
        print(f"       en réponse à     {m['enReponseA']}")
    if m["descriptionContenu"]:
        print(f"       description      {m['descriptionContenu']}")
    print(f"       sujets cités     {', '.join(m['sujetsCites']) or '-'}")
    if m["identifiantDeFile"]:
        print(f"       file (relais)    {m['identifiantDeFile']}")
    print(f"       {m['octets']} octets, SHA-256 {m['sha256']}")
PY

if [[ "$ETAT_ENVOI" == "non-consigne" ]]; then
  echo "== Reconstitution de l'envoi, d'après les retours qui citent son sujet"
  R="$(DEPUIS="$DEPUIS" BATCH="$BATCH" json_depuis_env batchId=BATCH depuis=DEPUIS \
       | appeler POST "${FONCTION}/reconcilier" corps)"
  R="$R" python3 - <<'PY'
import json, os
brut = os.environ["R"]
corps, code = brut.rsplit("\n", 1)
d = json.loads(corps) if corps.strip().startswith("{") else {"erreur": corps}
print(f"   HTTP {code}")
if d.get("reconstitue"):
    t = d["tentative"]
    print(f"   sujet            {d['sujet']}")
    print(f"   envoyé le        {t['completed_at']}  (heure du compostage)")
    print(f"   file (relais)    {t['remote_message_id'] or '-'}")
    print(f"   preuves          {len(d['preuves'])} retour(s) : " + ", ".join(p['remoteId'] for p in d['preuves']))
else:
    print(f"   {d.get('erreur')}")
    if d.get("sujets"):
        print(f"   sujets trouvés : {', '.join(d['sujets'])}")
PY
  if [[ "$(statut "$R")" != "200" ]]; then
    echo
    echo "== Envoi non consigné : AUCUN RETOUR IMPORTÉ. Ils restent dans la BAL ;"
    echo "   relancer ce script quand un retour citant le sujet sera arrivé."
    exit 2
  fi
fi

relever_et_archiver "$DEPUIS" "$ARCHIVE"

echo "== État du lot en base"
ETAT="$(lire "état du lot" GET "${URL}/rest/v1/teletransmissions?select=invoice_number,lot_number,b2_filename,b2_sha256,b2_file_id,sent_at,transport,attempt_number,smtp_message_id,status,return_kind,return_reference,return_received_at&batch_id=eq.${BATCH}")"
ETAT="$ETAT" python3 - <<'PY'
import json, os
for ligne in json.loads(os.environ["ETAT"]):
    for cle, valeur in ligne.items():
        print(f"   {cle:20} {valeur if valeur is not None else '-'}")
PY
echo
echo "== Aucun envoi. Rien n'a été supprimé de la BAL."
