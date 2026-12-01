#!/usr/bin/env bash
# =============================================================================
# Verse un cas passant, déjà transmis, dans le dossier de pré-examen CNDA.
#
#   ./supabase/scripts/cnda_dossier_cas.sh --projet <réf.> --cas 01 --lot LOT-2026-001 \
#       --societe "TAXIS CNDA" [--email <compte>]
#
# Pour le dépôt (01_cas_passants/CASxx/b2/) : le fichier B2 TEL QU'IL EST PARTI —
# les enregistrements de 128 octets bout à bout, sans séparateur, comme le
# transport les remet au Frontal. La base garde, elle, une ligne par
# enregistrement : son empreinte est vérifiée avant toute écriture.
#
# Pour la traçabilité interne (90_tracabilite_interne/CASxx/) : la version
# lisible du fichier et une fiche — facture, lot, identifiant de fichier,
# sujet, date d'envoi, réponse du relais, statut, dernier retour.
#
# Tout passe par l'API (HTTPS), sous la session de l'utilisateur de la société :
# rien n'est lu que la RLS ne lui montre. Aucun envoi, aucune écriture en base.
# =============================================================================
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,6p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" CAS="" LOT="" SOCIETE_ATTENDUE=""
CAMPAGNE_COMPTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet)  PROJET="$2";           shift 2 ;;
    --cas)     CAS="$2";              shift 2 ;;
    --lot)     LOT="$2";              shift 2 ;;
    --societe) SOCIETE_ATTENDUE="$2"; shift 2 ;;
    --email)   CAMPAGNE_COMPTE="$2";  shift 2 ;;
    *) usage ;;
  esac
done
for requis in PROJET CAS LOT SOCIETE_ATTENDUE; do
  [[ -n "${!requis}" ]] || usage
done
[[ "$CAS" =~ ^[0-9]{2}(BIS)?$ ]] || echec "--cas attend 01 à 23, ou 15BIS"
DOSSIER="${CNDA_DOSSIER_DIR:-$HOME/Developer/tsf-hors-git/dossier-preexamen-cnda}"
[[ -d "$DOSSIER/01_cas_passants/CAS${CAS}" ]] || echec "dossier du cas introuvable : $DOSSIER/01_cas_passants/CAS${CAS}"

preparer_session "$PROJET"
connecter

echo "== Lot ${LOT}"
LIGNE="$(lire "lecture du lot" GET "${URL}/rest/v1/transmission_batches?select=id,number,sent_at,companies(name)&number=eq.${LOT}")"
BATCH="$(LIGNE="$LIGNE" SOCIETE_ATTENDUE="$SOCIETE_ATTENDUE" python3 - 2>&1 <<'PY'
import json, os, sys
lots = json.loads(os.environ["LIGNE"])
if len(lots) != 1:
    sys.exit(f"{len(lots)} lot(s) de ce numéro pour cet utilisateur : il en faut exactement un")
lot = lots[0]
if (lot.get("companies") or {}).get("name") != os.environ["SOCIETE_ATTENDUE"]:
    sys.exit("le lot n'appartient pas à la société attendue")
if not lot["sent_at"]:
    sys.exit("le lot n'est pas transmis : seul un cas envoyé entre au dossier")
print(lot["id"])
PY
)" || echec "$BATCH"

FICHIER="$(lire "fichier du lot" GET "${URL}/rest/v1/transmission_files?select=filename,sha256,record_count,total_cents,content&batch_id=eq.${BATCH}")"
ETAT="$(lire "état du lot" GET "${URL}/rest/v1/teletransmissions?select=invoice_number,lot_number,b2_file_id,sent_at,status,return_kind,return_reference,return_received_at&batch_id=eq.${BATCH}")"
ENVOI="$(lire "tentative acceptée" GET "${URL}/rest/v1/transmissions?select=smtp_subject,remote_message_id,completed_at&batch_id=eq.${BATCH}&status=eq.accepte&order=attempt_number.desc&limit=1")"

echo "== Versement au dossier : ${DOSSIER}"
FICHIER="$FICHIER" ETAT="$ETAT" ENVOI="$ENVOI" DOSSIER="$DOSSIER" CAS="$CAS" python3 - <<'PY'
import hashlib, json, os, sys
e = os.environ
fichiers = json.loads(e["FICHIER"])
if len(fichiers) != 1:
    sys.exit(f"{len(fichiers)} fichier(s) pour ce lot : il en faut exactement un")
f = fichiers[0]
contenu = f["content"]
if hashlib.sha256(contenu.encode("utf-8")).hexdigest() != f["sha256"]:
    sys.exit("l'empreinte du fichier stocké ne correspond pas à son contenu : rien n'est écrit")
lignes = contenu.split("\n")
if not all(len(l) == 128 for l in lignes):
    sys.exit("un enregistrement ne fait pas 128 caractères : rien n'est écrit")
transmis = "".join(lignes).encode("ascii")

etat = json.loads(e["ETAT"])[0]
envoi = (json.loads(e["ENVOI"]) or [{}])[0]
depot = os.path.join(e["DOSSIER"], "01_cas_passants", f"CAS{e['CAS']}", "b2")
interne = os.path.join(e["DOSSIER"], "90_tracabilite_interne", f"CAS{e['CAS']}")
os.makedirs(interne, exist_ok=True)
os.makedirs(depot, exist_ok=True)

with open(os.path.join(depot, f["filename"]), "wb") as sortie:
    sortie.write(transmis)
with open(os.path.join(interne, f["filename"] + ".lisible.txt"), "w", encoding="ascii") as sortie:
    sortie.write(contenu + "\n")

fiche = f"""# Cas {e['CAS']} — fiche de traçabilité

| | |
|---|---|
| N° de facture | {etat['invoice_number']} |
| N° de lot | {etat['lot_number']} |
| ID fichier B2 (T0 50-55) | {etat['b2_file_id']} |
| Fichier | {f['filename']} — {f['record_count']} enregistrements, total {f['total_cents'] / 100:.2f} € |
| Fichier déposé (tel que transmis) | {len(transmis)} octets, SHA-256 {hashlib.sha256(transmis).hexdigest()} |
| Fichier en base (un enregistrement par ligne) | {len(contenu.encode())} octets, SHA-256 {f['sha256']} |
| Sujet SMTP | {envoi.get('smtp_subject', '-')} |
| Envoyé le | {etat['sent_at']} |
| Relais | {envoi.get('remote_message_id', '-')} |
| Statut | {etat['status']} |
| Dernier retour | {etat.get('return_kind') or 'aucun'} {etat.get('return_reference') or ''} {etat.get('return_received_at') or ''} |
"""
with open(os.path.join(interne, "fiche.md"), "w", encoding="utf-8") as sortie:
    sortie.write(fiche)

# La colonne « Preuve B2 » du suivi passe à « versé » pour ce cas, et pour lui seul.
import re
retenus = {"15", "15BIS", "16", "19", "20", "22", "23"}
libelle = ("15 Bis" if e["CAS"] == "15BIS" else e["CAS"]) + (" ★" if e["CAS"] in retenus else "")
for nom in ("SUIVI.md", "README.md"):
    chemin = os.path.join(e["DOSSIER"], nom)
    if not os.path.exists(chemin):
        continue
    lignes = open(chemin, encoding="utf-8").read().split("\n")
    for i, l in enumerate(lignes):
        if l.startswith(f"| {libelle} |"):
            c = l.split("|")
            if len(c) > 5:
                c[5] = " versé "
                lignes[i] = "|".join(c)
    open(chemin, "w", encoding="utf-8").write("\n".join(lignes))
print(f"   déposé    01_cas_passants/CAS{e['CAS']}/b2/{f['filename']} ({len(transmis)} octets)")
print(f"   interne   90_tracabilite_interne/CAS{e['CAS']}/fiche.md et {f['filename']}.lisible.txt")
print(f"   plan      facture {etat['invoice_number']} · lot {etat['lot_number']} · ID {etat['b2_file_id']} · envoi {etat['sent_at'][:10]}")
print(f"   statut    {etat['status']}" + ("   ⚠ pas encore de RSP : à attendre avant le dépôt" if not etat.get("return_kind") else ""))
PY
echo
echo "== Aucun envoi, aucune écriture en base."
