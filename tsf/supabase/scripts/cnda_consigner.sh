#!/usr/bin/env bash
# =============================================================================
# Consigner en base un envoi CNDA parti sans trace, sur la preuve du relais.
#
#   ./supabase/scripts/cnda_consigner.sh --projet <réf.> --lot LOT-2026-001 \
#       --societe "TAXIS CNDA" --expediteur <BAL émettrice> --destination <BAL AMO> \
#       --preuve <extrait du journal Postfix du relais> [--email <compte>]
#
# RIEN N'EST RETRANSMIS : le script n'appelle jamais /send.
#
# La preuve est l'extrait du journal Postfix du relais (preuve_envoi.sh), relu
# ICI avant toute connexion. Il doit porter, pour un même identifiant de file :
#   · le dépôt authentifié par la BAL émettrice (sasl_username=) ;
#   · le Message-ID au format d'un compostage TSF — le transport écrit
#     « Message-ID: <compostage@domaine> », c'est par lui que le sujet se
#     retrouve ;
#   · la remise à la destination attendue : dsn=2.x.x, status=sent (250 …).
# Il manque une seule de ces lignes, et rien n'est consigné.
#
# Le sujet est recomposé depuis l'enveloppe du lot (émetteur, nombre de
# factures) et le compostage du Message-ID ; `reconcile_transmission_attempt`
# le revérifie en base, date l'envoi de son compostage et garde les lignes du
# journal comme provenance.
# =============================================================================
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,8p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" LOT="" SOCIETE_ATTENDUE="" EXPEDITEUR="" DESTINATION="" PREUVE=""
CAMPAGNE_COMPTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet)      PROJET="$2";           shift 2 ;;
    --lot)         LOT="$2";              shift 2 ;;
    --societe)     SOCIETE_ATTENDUE="$2"; shift 2 ;;
    --expediteur)  EXPEDITEUR="$2";       shift 2 ;;
    --destination) DESTINATION="$2";      shift 2 ;;
    --preuve)      PREUVE="$2";           shift 2 ;;
    --email)       CAMPAGNE_COMPTE="$2";  shift 2 ;;
    *) usage ;;
  esac
done
for requis in PROJET LOT SOCIETE_ATTENDUE EXPEDITEUR DESTINATION PREUVE; do
  [[ -n "${!requis}" ]] || usage
done
[[ -r "$PREUVE" ]] || echec "preuve illisible : ${PREUVE}"

echo "== Preuve du relais : ${PREUVE}"
# Relue AVANT la connexion : une preuve incomplète n'ouvre aucune session.
ANALYSE="$(PREUVE="$PREUVE" EXPEDITEUR="$EXPEDITEUR" DESTINATION="$DESTINATION" python3 - 2>&1 <<'PY'
import hashlib, json, os, re, sys
brut = open(os.environ["PREUVE"], encoding="utf-8").read()
lignes = [l for l in brut.splitlines() if "postfix/" in l and not l.startswith("#")]
dest, exp = os.environ["DESTINATION"], os.environ["EXPEDITEUR"]

remises = [l for l in lignes if f"to=<{dest}>" in l and re.search(r"dsn=2\.\d+\.\d+, status=sent \(250 ", l)]
if len(remises) != 1:
    sys.exit(f"{len(remises)} ligne(s) de remise « status=sent (250 …) » vers {dest} : il en faut exactement une")
remise = remises[0]
file_ = re.search(r"postfix/[a-z/]+\[\d+\]: ([0-9A-Za-z]+): to=", remise).group(1)
de_la_file = [l for l in lignes if f" {file_}: " in l]

depot = [l for l in de_la_file if f"sasl_username={exp}" in l]
if not depot:
    sys.exit(f"la file {file_} n'a pas été déposée par {exp} : ce n'est pas un envoi de la BAL")
mid = [m for l in de_la_file for m in re.findall(r"message-id=<([0-9]{19})@[^>]+>", l)]
if len(mid) != 1:
    sys.exit(f"la file {file_} ne porte pas un Message-ID au format d'un compostage TSF")

print(json.dumps({
    "file": file_,
    "compostage": mid[0],
    "remise": remise.split(" ", 1)[0],
    "relais": re.search(r"relay=([^,]+)", remise).group(1),
    "reponse": re.search(r"status=sent \((250 [^)]*)\)", remise).group(1),
    "lignes": de_la_file,
    "sha256": hashlib.sha256(brut.encode("utf-8")).hexdigest(),
}))
PY
)" || echec "preuve insuffisante : ${ANALYSE}"
ANALYSE="$ANALYSE" python3 - <<'PY'
import json, os
a = json.loads(os.environ["ANALYSE"])
print(f"   file du relais   {a['file']}")
print(f"   compostage       {a['compostage']}  (Message-ID)")
print(f"   remis le         {a['remise']}  via {a['relais']}")
print(f"   réponse          {a['reponse']}")
print(f"   extrait          {len(a['lignes'])} ligne(s), SHA-256 {a['sha256']}")
PY

preparer_session "$PROJET"
connecter

echo "== Lot ${LOT}"
LIGNE="$(lire "lecture du lot" GET "${URL}/rest/v1/transmission_batches?select=id,number,status,sent_at,companies(name,siret)&number=eq.${LOT}")"
BATCH="$(LIGNE="$LIGNE" SOCIETE_ATTENDUE="$SOCIETE_ATTENDUE" python3 - 2>&1 <<'PY'
import json, os, sys
lots = json.loads(os.environ["LIGNE"])
if len(lots) != 1:
    sys.exit(f"{len(lots)} lot(s) de ce numéro pour cet utilisateur : il en faut exactement un")
lot = lots[0]
societe = (lot.get("companies") or {}).get("name", "")
if societe != os.environ["SOCIETE_ATTENDUE"]:
    sys.exit(f"le lot appartient à « {societe} », pas à « {os.environ['SOCIETE_ATTENDUE']} »")
if lot["sent_at"]:
    sys.exit(f"l'envoi est déjà consigné (envoyé le {lot['sent_at']}) : rien à faire")
print(lot["id"])
PY
)" || echec "$BATCH"
echo "   société ${SOCIETE_ATTENDUE}, envoi non consigné en base"

echo "== Consignation, sans retransmission"
ENVELOPPE="$(lire "enveloppe du lot" POST "${URL}/rest/v1/rpc/b2_smtp_envelope" "$(BATCH="$BATCH" json_depuis_env p_batch_id=BATCH)")"
DEMANDE="$(ANALYSE="$ANALYSE" ENVELOPPE="$ENVELOPPE" BATCH="$BATCH" PREUVE="$PREUVE" python3 - <<'PY'
import json, os
a = json.loads(os.environ["ANALYSE"])
e = json.loads(os.environ["ENVELOPPE"]); e = e[0] if isinstance(e, list) else e
sujet = f"IR/{e['exercice']}/{a['compostage']}/{int(e['invoice_count']):05d}"
print(json.dumps({
    "p_batch_id": os.environ["BATCH"],
    "p_smtp_subject": sujet,
    "p_remote_message_id": f"{a['file']} (file du relais) ; remis au RSV : {a['reponse']}",
    "p_evidence": [{
        "source": "journal Postfix du relais",
        "extrait": os.path.basename(os.environ["PREUVE"]),
        "sha256": a["sha256"],
        "file": a["file"],
        "message_id": f"{a['compostage']}@…",
        "remise": a["remise"],
        "relais": a["relais"],
        "reponse": a["reponse"],
        "lignes": a["lignes"],
    }],
}))
PY
)"
R="$(lire "consignation" POST "${URL}/rest/v1/rpc/reconcile_transmission_attempt" "$DEMANDE")"
R="$R" python3 - <<'PY'
import json, os
t = json.loads(os.environ["R"])
for cle in ("attempt_number", "status", "transport", "smtp_subject", "compostage", "completed_at", "remote_message_id", "content_sha256"):
    print(f"   {cle:18} {t.get(cle)}")
PY

echo "== État du lot en base"
ETAT="$(lire "état du lot" GET "${URL}/rest/v1/teletransmissions?select=invoice_number,lot_number,b2_filename,b2_sha256,sent_at,status&batch_id=eq.${BATCH}")"
ETAT="$ETAT" python3 - <<'PY'
import json, os
for ligne in json.loads(os.environ["ETAT"]):
    for cle, valeur in ligne.items():
        print(f"   {cle:18} {valeur if valeur is not None else '-'}")
PY
echo
echo "== Envoi consigné. Rien n'a été retransmis."
