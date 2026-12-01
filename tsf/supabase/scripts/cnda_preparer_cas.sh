#!/usr/bin/env bash
# =============================================================================
# Prépare plusieurs cas CNDA et affiche leur aperçu. AUCUN ENVOI, AUCUNE MISE EN
# FILE : les lots sont construits (préparés, validés, mis en lot, fichier B2
# produit) mais ne sont PAS ajoutés à file_envoi.txt — le veilleur ne les enverra
# pas. L'envoi reste l'affaire de cnda_envoi.sh, un lot à la fois, sur accord.
#
#   ./supabase/scripts/cnda_preparer_cas.sh --projet <réf.> \
#       [--email <compte>] [--cas "01 02 03"]     # défaut : les 24 cas passants
#
# Tout se fait SOUS LA SESSION DE L'UTILISATEUR (mot de passe sans écho ; ni lui
# ni le jeton ne passent en argument, ne s'affichent ou ne s'écrivent). Aucune
# clé de service, aucun contournement.
# =============================================================================
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,14p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" CAMPAGNE_COMPTE="" CAS_LISTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --email)  CAMPAGNE_COMPTE="$2"; shift 2 ;;
    --cas)    CAS_LISTE="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" ]] || usage

# Les 24 cas passants du cahier (01–14, 15, 15 Bis, 16–23).
if [[ -z "$CAS_LISTE" ]]; then
  CAS=(01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 "15 Bis" 16 17 18 19 20 21 22 23)
else
  # découpe sur les virgules, en gardant « 15 Bis »
  IFS=',' read -r -a CAS <<< "$CAS_LISTE"
fi

preparer_session "$PROJET"
connecter

rpc() {
  local r code
  r="$(printf '%s' "$2" | appeler POST "${URL}/rest/v1/rpc/$1" corps)"
  code="$(statut "$r")"
  [[ "$code" == 2?? ]] || { echo "ERRPC $1 HTTP ${code} $(corps "$r" | head -c 200)"; return 1; }
  corps "$r"
}

printf '\n%-8s %-12s %-14s %-4s %-6s %-6s %-6s %-6s %-9s %s\n' \
  CAS FACTURE LOT ID T6acte T6t2 T5t4 TAILLE PREFLIGHT SHA256
printf '%s\n' "----------------------------------------------------------------------------------------------------"

OK=0; KO=0
for c in "${CAS[@]}"; do
  titre="Flux corrigé — CNDA cas ${c}"
  inv="$(rpc cnda_prepare_case "$(C="$c" T="$titre" python3 -c 'import json,os;print(json.dumps({"p_case_code":os.environ["C"],"p_title":os.environ["T"]}))')")" || { printf '%-8s ÉCHEC préparation : %s\n' "$c" "$inv"; KO=$((KO+1)); continue; }
  inv_id="$(printf '%s' "$inv" | python3 -c 'import sys,json;d=json.load(sys.stdin);d=d[0] if isinstance(d,list) else d;print(d["id"])' 2>/dev/null)"
  [[ -n "$inv_id" ]] || { printf '%-8s ÉCHEC : id facture illisible\n' "$c"; KO=$((KO+1)); continue; }
  rpc transition_invoice "$(I="$inv_id" python3 -c 'import json,os;print(json.dumps({"p_invoice_id":os.environ["I"],"p_new_status":"a_facturer"}))')" >/dev/null || { printf '%-8s ÉCHEC validation\n' "$c"; KO=$((KO+1)); continue; }
  bat="$(rpc create_transmission_batch "$(I="$inv_id" python3 -c 'import json,os;print(json.dumps({"p_invoice_ids":[os.environ["I"]]}))')")" || { printf '%-8s ÉCHEC lot\n' "$c"; KO=$((KO+1)); continue; }
  bat_id="$(printf '%s' "$bat" | python3 -c 'import sys,json;d=json.load(sys.stdin);d=d[0] if isinstance(d,list) else d;print(d["id"])')"
  rpc build_b2_file "$(B="$bat_id" python3 -c 'import json,os;print(json.dumps({"p_batch_id":os.environ["B"]}))')" >/dev/null || { printf '%-8s ÉCHEC fichier\n' "$c"; KO=$((KO+1)); continue; }
  file="$(lire "fichier" GET "${URL}/rest/v1/transmission_files?batch_id=eq.${bat_id}&select=filename,content,sha256&order=created_at.desc&limit=1")" || { printf '%-8s ÉCHEC lecture\n' "$c"; KO=$((KO+1)); continue; }
  ctrl="$(lire "préflight" POST "${URL}/rest/v1/rpc/b2_file_preflight" "$(B="$bat_id" python3 -c 'import json,os;print(json.dumps({"p_batch_id":os.environ["B"]}))')")" || ctrl='[]'
  fact="$(lire "facture" GET "${URL}/rest/v1/invoices?id=eq.${inv_id}&select=number" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["number"] if d else "?")')"
  CAS="$c" FACT="$fact" FILE="$file" CTRL="$ctrl" python3 - <<'PY'
import os, json, hashlib
f = json.loads(os.environ["FILE"]); f = f[0] if isinstance(f, list) else f
recs = [r for r in f["content"].split("\n") if r]
transmis = "".join(recs)
def rec(t): return next((r for r in recs if r[:1]==t and r[:3] not in ('000','999')), "")
t5, t6 = rec('5'), rec('6')
def s(r,a,b): return r[a-1:b]
ctrl = json.loads(os.environ["CTRL"]) if os.environ["CTRL"] else []
errs = [c for c in ctrl if c.get("severity")=="error"]
lot = f["filename"].split("_")[1].replace(".b2","")
idf = f["filename"].split("-")[-1].replace(".b2","")
sha = hashlib.sha256(transmis.encode("latin-1")).hexdigest()
print("%-8s %-12s %-14s %-4s %-6s %-6s %-6s %-6d %-9s %s" % (
  os.environ["CAS"], os.environ["FACT"], lot, idf,
  s(t6,14,17), s(t6,18,21), s(t5,39,41), len(transmis.encode("latin-1")),
  "OK" if not errs else ("ERR:%d"%len(errs)), sha))
PY
  OK=$((OK+1))
done

printf '%s\n' "----------------------------------------------------------------------------------------------------"
echo "Préparés : ${OK} — échecs : ${KO}. RIEN N'A ÉTÉ ENVOYÉ, RIEN N'A ÉTÉ MIS EN FILE."
echo "T6acte = pied de lot nb lignes actes (14-17) ; T6t2 = comptabilisation type 2 (18-21) ; T5t4 = type 5 nb type 4 (39-41)."
