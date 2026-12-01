#!/usr/bin/env bash
# =============================================================================
# Test technique CNDA n° 1 — « Gestion des messages de service » : envoi du
# fichier d'un lot dont le numéro émetteur (type 000, positions 6-19) est
# remplacé par XXXXXXXXXXXXXX, par la route /test-technique de la fonction.
#
#   ./supabase/scripts/cnda_test_technique.sh --projet <réf.> --lot LOT-2026-012 \
#       --societe "TAXIS CNDA" --destination <BAL AMO> --expediteur <BAL émettrice> \
#       --agrement TESTCNDA0100 --sha256 <empreinte du fichier du lot> [--email <compte>]
#
# Mêmes garanties que cnda_envoi.sh : chaque valeur validée est relue sous la
# session de l'utilisateur juste avant l'envoi ; un seul écart, et rien ne
# part. Le même journal local verrouille tout lot déjà tenté. En plus :
#
#   · le fichier ALTÉRÉ est relu et comparé au fichier du lot — seules les
#     positions 6 à 19 du type 000 diffèrent, et elles valent XXXXXXXXXXXXXX ;
#   · le lot doit être neuf : préparé, jamais transmis.
#
# Le 2111 attendu se relève ensuite comme tout retour : le veilleur de
# campagne (cnda_campagne.sh) le fait toutes les dix minutes.
# =============================================================================
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,9p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" LOT="" SOCIETE_ATTENDUE="" DESTINATION="" EXPEDITEUR="" AGREMENT="" SHA=""
CAMPAGNE_COMPTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet)      PROJET="$2";           shift 2 ;;
    --lot)         LOT="$2";              shift 2 ;;
    --societe)     SOCIETE_ATTENDUE="$2"; shift 2 ;;
    --destination) DESTINATION="$2";      shift 2 ;;
    --expediteur)  EXPEDITEUR="$2";       shift 2 ;;
    --agrement)    AGREMENT="$2";         shift 2 ;;
    --sha256)      SHA="$2";              shift 2 ;;
    --email)       CAMPAGNE_COMPTE="$2";  shift 2 ;;
    *) usage ;;
  esac
done
for requis in PROJET LOT SOCIETE_ATTENDUE DESTINATION EXPEDITEUR AGREMENT SHA; do
  [[ -n "${!requis}" ]] || usage
done

preparer_session "$PROJET"
connecter

echo "== Lot ${LOT} — test technique"
LIGNE="$(lire "lecture du lot" GET "${URL}/rest/v1/transmission_batches?select=id,number,status,sent_at,companies(name,siret)&number=eq.${LOT}")"
BATCH="$(LIGNE="$LIGNE" python3 - 2>&1 <<'PY'
import json, os, sys
lots = json.loads(os.environ["LIGNE"])
if len(lots) != 1:
    sys.exit(f"{len(lots)} lot(s) de ce numéro pour cet utilisateur : il en faut exactement un")
lot = lots[0]
if lot["sent_at"] or lot["status"] != "prepare":
    sys.exit(f"le lot {lot['number']} n'est pas neuf (statut {lot['status']}, envoyé {lot['sent_at']}) : "
             "le test technique utilise un lot jamais transmis")
print(lot["id"], (lot.get("companies") or {}).get("siret") or "sans-siret")
PY
)" || echec "$BATCH"
read -r BATCH SIRET <<<"$BATCH"

JOURNAL="${CNDA_JOURNAL_DIR:-$HOME/Developer/tsf-hors-git/cnda-envois}/${SIRET}_${LOT}.log"
if [[ -e "$JOURNAL" ]]; then
  echec "une tentative d'envoi de ${LOT} est déjà consignée dans ${JOURNAL} : rien ne repart avant réconciliation."
fi

echo "== Contrôles avant envoi, sous la session de l'utilisateur"
FICHIER="$(lire "lecture du fichier" GET "${URL}/rest/v1/transmission_files?select=filename,sha256,record_count,total_cents,content&batch_id=eq.${BATCH}")"
TECH="$(lire "fichier du test technique" POST "${URL}/rest/v1/rpc/b2_technical_test_file" \
  "$(BATCH="$BATCH" json_depuis_env p_batch_id=BATCH)")"
FACTURES="$(lire "lecture des factures" GET "${URL}/rest/v1/transmission_batch_invoices?select=invoices(number)&batch_id=eq.${BATCH}")"
ENVELOPPE="$(lire "composition de l'enveloppe" POST "${URL}/rest/v1/rpc/b2_smtp_envelope" \
  "$(BATCH="$BATCH" json_depuis_env p_batch_id=BATCH)")"
CONFIG="$(lire "configuration du transport" GET "${FONCTION}/config")"

LIGNE="$LIGNE" FICHIER="$FICHIER" TECH="$TECH" FACTURES="$FACTURES" ENVELOPPE="$ENVELOPPE" CONFIG="$CONFIG" \
SOCIETE_ATTENDUE="$SOCIETE_ATTENDUE" DESTINATION="$DESTINATION" EXPEDITEUR="$EXPEDITEUR" \
AGREMENT="$AGREMENT" SHA="$SHA" python3 - <<'PY' || echec "contrôles avant envoi non satisfaits : AUCUN ENVOI"
import json, os, sys
e = os.environ
lot = json.loads(e["LIGNE"])[0]
f = json.loads(e["FICHIER"])[0]
t = json.loads(e["TECH"])
t = t[0] if isinstance(t, list) else t
env = json.loads(e["ENVELOPPE"])
env = env[0] if isinstance(env, list) else env
conf = json.loads(e["CONFIG"]).get("configuration") or {}
factures = ", ".join(x["invoices"]["number"] for x in json.loads(e["FACTURES"]) if x.get("invoices"))
societe = lot.get("companies") or {}

origine = f["content"].split("\n")
altere = t["content"].split("\n")
tete_o, tete_a = origine[0], altere[0]
alteration_ok = (tete_a[5:19] == "X" * 14 and len(tete_a) == len(tete_o)
                 and tete_a[:5] == tete_o[:5] and tete_a[19:] == tete_o[19:]
                 and altere[1:] == origine[1:])
type6 = [l for l in f["content"].split("\n") if l.startswith("6")]
agrement = e["AGREMENT"] if type6 and all(e["AGREMENT"] in l for l in type6) else "absent du Type 6"

controles = [
    ("Société",         e["SOCIETE_ATTENDUE"], societe.get("name", "")),
    ("Environnement",   "CNDA_TEST",           conf.get("environnement", "")),
    ("Chiffrement",     "aucun",               (conf.get("chiffrementContenu") or {}).get("mode", "")),
    ("From",            e["EXPEDITEUR"],       (conf.get("smtp") or {}).get("expediteur", "")),
    ("Destination",     e["DESTINATION"],      env.get("recipient_address", "")),
    ("Type 6 agrément", e["AGREMENT"],         agrement),
    ("SHA-256 du lot",  e["SHA"],              f["sha256"]),
    ("Altération",      "positions 6-19 seules, XXXXXXXXXXXXXX",
                        "positions 6-19 seules, XXXXXXXXXXXXXX" if alteration_ok else "NON CONFORME"),
]
ecarts = 0
for nom, attendu, lu in controles:
    ok = attendu == lu
    ecarts += not ok
    print(f"   {'OK   ' if ok else 'ÉCART'}  {nom:16} {lu}" + ("" if ok else f"   (attendu : {attendu})"))
print(f"          {'Lot':16} {lot['number']} — statut {lot['status']}, jamais transmis")
print(f"          {'Facture(s)':16} {factures or 'aucune'}")
print(f"          {'Émetteur réel':16} {t['altered_from']}  →  transmis : {tete_a[5:19]}")
print(f"          {'Fichier':16} {f['filename']} — {f['record_count']} enregistrements")
print(f"          {'Sujet (aperçu)':16} {env.get('subject', '')} — compostage recalculé à l'envoi")
if ecarts:
    sys.exit(f"\n   {ecarts} écart(s)")
PY

echo "== Envoi du test technique — il part maintenant"
DEBUT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p "$(dirname "$JOURNAL")"
printf 'lot %s (lot_id %s, SIRET %s) — /test-technique demandé à %s UTC\n' "$LOT" "$BATCH" "$SIRET" "$DEBUT" >>"$JOURNAL"
ENVOI="$(BATCH="$BATCH" json_depuis_env batchId=BATCH | appeler POST "${FONCTION}/test-technique" corps)"
FIN="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'rendu à %s UTC — HTTP %s\n%s\n' "$FIN" "$(statut "$ENVOI")" "$(corps "$ENVOI")" >>"$JOURNAL"

echo "   demandé à ${DEBUT} UTC, rendu à ${FIN} UTC — HTTP $(statut "$ENVOI")"
echo "   reçu de la fonction, tel quel :"
corps "$ENVOI" | python3 -m json.tool 2>/dev/null || corps "$ENVOI"

echo "== Ce que la base a enregistré"
ETAT="$(lire "relecture du lot" GET "${URL}/rest/v1/transmission_batches?select=number,status,sent_at&id=eq.${BATCH}")"
TENTATIVE="$(lire "relecture de la tentative" GET "${URL}/rest/v1/transmissions?select=attempt_number,status,transport,remote_message_id,smtp_subject,compostage,content_sha256,idempotency_key,completed_at&batch_id=eq.${BATCH}&order=attempt_number.desc&limit=1")"
ETAT="$ETAT" TENTATIVE="$TENTATIVE" python3 - <<'PY'
import json, os
lot = json.loads(os.environ["ETAT"])[0]
print(f"   lot {lot['number']} : statut {lot['status']}, envoyé le {lot['sent_at'] or '-'}")
for t in json.loads(os.environ["TENTATIVE"]):
    for cle, valeur in t.items():
        print(f"   {cle:18} {valeur}")
PY

echo
if [[ "$(statut "$ENVOI")" != "200" ]]; then
  echo "== TEST TECHNIQUE NON CONFIRMÉ pour ${LOT} : HTTP $(statut "$ENVOI"). Le message a pu partir quand même."
  echo "   Tentative consignée dans ${JOURNAL}. NE PAS RELANCER."
  exit 1
fi
echo "== Test technique envoyé : ${LOT}. Le 2111 se relève par le veilleur de campagne."
