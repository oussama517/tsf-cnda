#!/usr/bin/env bash
# =============================================================================
# Envoi d'un lot CNDA au Frontal, par la fonction de transport déployée.
#
#   ./supabase/scripts/cnda_envoi.sh --projet <réf.> --lot LOT-2026-001 \
#       --societe "TAXIS CNDA" --destination <BAL AMO> --expediteur <BAL émettrice> \
#       --agrement <n° d'agrément du Type 6> --sha256 <empreinte du fichier validé> \
#       [--email <compte de la société>] [--releve-depuis <instant ISO UTC>]
#
# POURQUOI UN SCRIPT, ET PAS UN APPEL DIRECT
#
# La fonction refuse nommément la clé de service : elle ne porte aucune société,
# et les fonctions de la base rejetteraient l'appel. L'envoi part donc avec le
# JETON DE L'UTILISATEUR de la société concernée — obtenu ici, à l'écran, par un
# mot de passe lu sans écho. Ni le mot de passe ni le jeton ne passent en
# argument de commande, ne s'affichent, ni ne s'écrivent sur disque.
#
# CE QUI EST VÉRIFIÉ AVANT QUE RIEN NE PARTE
#
# Chaque valeur validée à l'aperçu est redemandée en argument, puis relue sous
# la session de l'utilisateur, juste avant l'envoi : société du lot, profil
# CNDA_TEST, flux non chiffré, BAL émettrice, destination, agrément du Type 6,
# empreinte du fichier. Un seul écart, et le script s'arrête sans envoyer.
#
# Le script n'envoie qu'UN lot, celui qui est nommé, affiche le reçu tel que le
# Frontal l'a rendu, puis l'état que la base a enregistré. Avec --releve-depuis,
# il relève ensuite la BAL dans la même session : import des retours reçus depuis
# la borne et copie locale du brut. Sans cette option, il ne relève rien.
# =============================================================================
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,9p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" LOT="" SOCIETE_ATTENDUE="" DESTINATION="" EXPEDITEUR="" AGREMENT="" SHA="" RELEVE_DEPUIS=""
CAMPAGNE_COMPTE=""
ARGUMENTS=("$@")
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
    --releve-depuis) RELEVE_DEPUIS="$2";  shift 2 ;;
    *) usage ;;
  esac
done
for requis in PROJET LOT SOCIETE_ATTENDUE DESTINATION EXPEDITEUR AGREMENT SHA; do
  [[ -n "${!requis}" ]] || usage
done

# LE TEST TECHNIQUE CNDA. Un lot désigné par une demande posée à la main —
# cnda-envois/test_technique/<LOT>.demande — ne part pas par /send : il est
# remis, avec les mêmes arguments, au script du test technique, qui refait ses
# propres contrôles (lot neuf, altération limitée aux positions 6 à 19 du type
# 000) et le même journal local. C'est ce qui permet au veilleur de campagne de
# le porter sous sa session. Aucun autre lot n'emprunte ce chemin.
DEMANDE_TECH="${CNDA_JOURNAL_DIR:-$HOME/Developer/tsf-hors-git/cnda-envois}/test_technique/${LOT}.demande"
if [[ -e "$DEMANDE_TECH" ]]; then
  echo "== ${LOT} : demande de test technique trouvée (${DEMANDE_TECH}) — remis à cnda_test_technique.sh"
  exec "$(dirname "${BASH_SOURCE[0]}")/cnda_test_technique.sh" "${ARGUMENTS[@]}"
fi

preparer_session "$PROJET"
connecter

echo "== Lot ${LOT} — recherche de son identifiant"
# Le numéro de lot n'est unique QUE dans sa société : la campagne GIE et la
# campagne CNDA portent toutes deux un « LOT-2026-001 ». La RLS les sépare déjà,
# puisque le jeton est celui d'un utilisateur d'une seule société — mais la
# sécurité de l'envoi ne repose pas sur elle seule : la société est relue avec le
# lot, comparée à celle attendue, et un résultat ambigu arrête tout.
LIGNE="$(lire "lecture du lot" GET "${URL}/rest/v1/transmission_batches?select=id,number,status,sent_at,companies(name,siret)&number=eq.${LOT}")"
BATCH="$(LIGNE="$LIGNE" python3 - 2>&1 <<'PY'
import json, os, sys
lots = json.loads(os.environ["LIGNE"])
if not lots:
    sys.exit("aucun lot de ce numéro dans la société de l'utilisateur connecté")
if len(lots) > 1:
    sys.exit(f"{len(lots)} lots portent ce numéro pour cet utilisateur : rien ne part sur une ambiguïté")
lot = lots[0]
if lot["sent_at"]:
    sys.exit(f"le lot {lot['number']} a déjà été transmis le {lot['sent_at']} : "
             "un rang déjà reçu est refusé par le Frontal")
print(lot["id"], (lot.get("companies") or {}).get("siret") or "sans-siret")
PY
)" || echec "$BATCH"
read -r BATCH SIRET <<<"$BATCH"

# JOURNAL LOCAL DES TENTATIVES. La base n'enregistre un envoi qu'APRÈS la remise
# SMTP : si cet enregistrement échoue, le Frontal a reçu le lot sans que la base
# le sache, et elle le dirait encore « jamais transmis ». Chaque appel à /send
# est donc consigné ici d'abord, hors du dépôt, et un lot déjà tenté ne repart
# pas d'ici tant qu'un humain n'a pas réconcilié la base avec ce journal.
JOURNAL="${CNDA_JOURNAL_DIR:-$HOME/Developer/tsf-hors-git/cnda-envois}/${SIRET}_${LOT}.log"
if [[ -e "$JOURNAL" ]]; then
  echec "une tentative d'envoi de ${LOT} est déjà consignée dans ${JOURNAL} : le Frontal l'a peut-être reçu. Rien ne repart avant réconciliation de la base."
fi

echo "== Contrôles avant envoi, sous la session de l'utilisateur"
FICHIER="$(lire "lecture du fichier" GET "${URL}/rest/v1/transmission_files?select=filename,sha256,record_count,total_cents,content&batch_id=eq.${BATCH}")"
FACTURES="$(lire "lecture des factures" GET "${URL}/rest/v1/transmission_batch_invoices?select=invoices(number)&batch_id=eq.${BATCH}")"
ENVELOPPE="$(lire "composition de l'enveloppe" POST "${URL}/rest/v1/rpc/b2_smtp_envelope" \
  "$(BATCH="$BATCH" json_depuis_env p_batch_id=BATCH)")"
CONFIG="$(lire "configuration du transport" GET "${FONCTION}/config")"

LIGNE="$LIGNE" FICHIER="$FICHIER" FACTURES="$FACTURES" ENVELOPPE="$ENVELOPPE" CONFIG="$CONFIG" \
SOCIETE_ATTENDUE="$SOCIETE_ATTENDUE" DESTINATION="$DESTINATION" EXPEDITEUR="$EXPEDITEUR" \
AGREMENT="$AGREMENT" SHA="$SHA" python3 - <<'PY' || echec "contrôles avant envoi non satisfaits : AUCUN ENVOI"
import json, os, sys
e = os.environ
lot = json.loads(e["LIGNE"])[0]
fichiers = json.loads(e["FICHIER"])
if len(fichiers) != 1:
    sys.exit(f"   {len(fichiers)} fichier(s) pour ce lot : il en faut exactement un")
f = fichiers[0]
env = json.loads(e["ENVELOPPE"])
env = env[0] if isinstance(env, list) else env
conf = json.loads(e["CONFIG"]).get("configuration") or {}
type6 = [l for l in f["content"].split("\n") if l.startswith("6")]
factures = ", ".join(x["invoices"]["number"] for x in json.loads(e["FACTURES"]) if x.get("invoices"))
societe = lot.get("companies") or {}
agrement = e["AGREMENT"] if type6 and all(e["AGREMENT"] in l for l in type6) else "absent du Type 6"

controles = [
    ("Société",         e["SOCIETE_ATTENDUE"], societe.get("name", "")),
    ("Environnement",   "CNDA_TEST",           conf.get("environnement", "")),
    ("Chiffrement",     "aucun",               (conf.get("chiffrementContenu") or {}).get("mode", "")),
    ("From",            e["EXPEDITEUR"],       (conf.get("smtp") or {}).get("expediteur", "")),
    ("Destination",     e["DESTINATION"],      env.get("recipient_address", "")),
    ("Type 6 agrément", e["AGREMENT"],         agrement),
    ("SHA-256",         e["SHA"],              f["sha256"]),
]
ecarts = 0
for nom, attendu, lu in controles:
    ok = attendu == lu
    ecarts += not ok
    print(f"   {'OK   ' if ok else 'ÉCART'}  {nom:16} {lu}" + ("" if ok else f"   (attendu : {attendu})"))
print(f"          {'Lot':16} {lot['number']} — statut {lot['status']}, jamais transmis")
print(f"          {'SIRET':16} {societe.get('siret', '?')}")
print(f"          {'Facture(s)':16} {factures or 'aucune'}")
print(f"          {'Fichier':16} {f['filename']} — {f['record_count']} enregistrements, "
      f"{len(f['content'])} octets, total {f['total_cents'] / 100:.2f} €")
print(f"          {'Content-Descr.':16} {env.get('content_description', '')}")
print(f"          {'Sujet (aperçu)':16} {env.get('subject', '')} — compostage recalculé à l'envoi")
if ecarts:
    sys.exit(f"\n   {ecarts} écart(s)")
PY

echo "== Envoi — il part maintenant"
DEBUT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p "$(dirname "$JOURNAL")"
printf 'lot %s (lot_id %s, SIRET %s) — /send demandé à %s UTC\n' "$LOT" "$BATCH" "$SIRET" "$DEBUT" >>"$JOURNAL"
ENVOI="$(BATCH="$BATCH" json_depuis_env batchId=BATCH | appeler POST "${FONCTION}/send" corps)"
FIN="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'rendu à %s UTC — HTTP %s\n%s\n' "$FIN" "$(statut "$ENVOI")" "$(corps "$ENVOI")" >>"$JOURNAL"

echo "   demandé à ${DEBUT} UTC, rendu à ${FIN} UTC — HTTP $(statut "$ENVOI")"
echo "   reçu de la fonction, tel quel :"
corps "$ENVOI" | python3 -m json.tool 2>/dev/null || corps "$ENVOI"

echo "== Ce que la base a enregistré"
ETAT="$(lire "relecture du lot" GET "${URL}/rest/v1/transmission_batches?select=number,status,sent_at&id=eq.${BATCH}")"
TENTATIVE="$(lire "relecture de la tentative" GET "${URL}/rest/v1/transmissions?select=attempt_number,status,transport,remote_message_id,smtp_subject,compostage,content_sha256,completed_at,error_code,error_message&batch_id=eq.${BATCH}&order=attempt_number.desc&limit=1")"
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
  echo "== ENVOI NON CONFIRMÉ pour ${LOT} : HTTP $(statut "$ENVOI"). Le message a pu partir quand même."
  echo "   Tentative consignée dans ${JOURNAL}. NE PAS RELANCER : réconcilier d'abord la base."
  exit 1
fi
echo "== Un seul lot envoyé : ${LOT}."
if [[ -n "$RELEVE_DEPUIS" ]]; then
  echo
  relever_et_archiver "$RELEVE_DEPUIS" "${CNDA_RETOURS_DIR:-$HOME/Developer/tsf-hors-git/cnda-retours}"
else
  echo "   La boîte de retour n'a pas été relevée."
fi
