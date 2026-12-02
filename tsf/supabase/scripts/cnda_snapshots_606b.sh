#!/usr/bin/env bash
# =============================================================================
# Instantanés des factures pour produire les 606b : un fichier JSON par facture, dans le
# dossier lu par le banc de rendu (B2RenderHarnessTests.testRenderPayloads).
#
#   ./supabase/scripts/cnda_snapshots_606b.sh --projet <réf.> [--email <compte>] \
#       --factures "15=F-2026-201,16=F-2026-203,19=F-2026-205,22=F-2026-174,23=F-2026-206" \
#       [--sortie /private/tmp/tsf-606b/in]
#
# Lecture seule, SOUS LA SESSION DE L'UTILISATEUR (mot de passe sans écho) : la fonction
# `b2_invoice_payload` est celle que l'application appelle pour produire un 606b. Chaque instantané
# est vérifié (numéro de facture, titre du cas) avant d'être écrit. Aucun envoi, aucune écriture
# en base.
# =============================================================================
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,13p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" CAMPAGNE_COMPTE="" FACTURES="" SORTIE="/private/tmp/tsf-606b/in"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet)   PROJET="$2";           shift 2 ;;
    --email)    CAMPAGNE_COMPTE="$2";  shift 2 ;;
    --factures) FACTURES="$2";         shift 2 ;;
    --sortie)   SORTIE="$2";           shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" && -n "$FACTURES" ]] || usage
mkdir -p "$SORTIE" || echec "dossier de sortie impossible : $SORTIE"

preparer_session "$PROJET"
connecter

OK=0
IFS=',' read -r -a PAIRES <<< "$FACTURES"
for paire in "${PAIRES[@]}"; do
  cas="${paire%%=*}"; numero="${paire#*=}"
  [[ "$cas" =~ ^[0-9]{2}$ && "$numero" =~ ^F-[0-9]{4}-[0-9]{3}$ ]] || echec "paire illisible : « $paire » (attendu 15=F-2026-201)"
  ligne="$(lire "facture ${numero}" GET "${URL}/rest/v1/invoices?number=eq.${numero}&select=id,number,title")"
  id="$(LIGNE="$ligne" CAS="$cas" NUMERO="$numero" python3 - <<'PY'
import json, os, re, sys
rows = json.loads(os.environ["LIGNE"])
if len(rows) != 1:
    sys.exit("%d facture(s) de ce numero : il en faut exactement une" % len(rows))
r = rows[0]
m = re.search(r"(?:Cas CNDA|CNDA cas)\s*(\d{2})", r.get("title") or "", re.I)
if not m or m.group(1) != os.environ["CAS"]:
    sys.exit("la facture %s est intitulee %r : ce n'est pas le cas %s" % (r["number"], r.get("title"), os.environ["CAS"]))
print(r["id"])
PY
)" || echec "facture ${numero} : $id"
  payload="$(lire "instantané ${numero}" POST "${URL}/rest/v1/rpc/b2_invoice_payload" \
    "$(I="$id" json_depuis_env p_invoice_id=I)")"
  fichier="${SORTIE}/CAS${cas}_${numero}.json"
  PAYLOAD="$payload" NUMERO="$numero" FICHIER="$fichier" python3 - <<'PY' || echec "instantané ${numero} invalide"
import json, os, sys
d = json.loads(os.environ["PAYLOAD"])
d = d[0] if isinstance(d, list) else d
# Le numero de la facture doit etre celui demande : un instantane d'une autre facture donnerait un
# papier qui ne correspond pas au flux.
if (d.get("invoice") or {}).get("number") != os.environ["NUMERO"]:
    sys.exit("instantane d'une autre facture : %s" % (d.get("invoice") or {}).get("number"))
chemin = os.environ["FICHIER"]
open(chemin, "w", encoding="utf-8").write(json.dumps(d, ensure_ascii=False))
print("   %s  %d octets" % (os.path.basename(chemin), os.path.getsize(chemin)))
PY
  OK=$((OK+1))
done
echo "== ${OK} instantané(s) écrit(s) dans ${SORTIE}. Rien n'a été envoyé ni écrit en base."
