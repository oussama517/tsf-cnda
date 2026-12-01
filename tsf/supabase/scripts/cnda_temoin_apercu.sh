#!/usr/bin/env bash
# =============================================================================
# Aperçu d'un flux témoin CNDA — construit un cas, produit son fichier B2, et
# l'affiche. AUCUN ENVOI.
#
#   ./supabase/scripts/cnda_temoin_apercu.sh --projet <réf.> --cas 01 \
#       [--titre "…"] [--email <compte de la société>]
#
# Tout se fait SOUS LA SESSION DE L'UTILISATEUR : l'e-mail peut être nommé, le
# mot de passe se saisit sans écho ; ni lui ni le jeton ne passent en argument,
# ne s'affichent ou ne s'écrivent. Aucune clé de service, aucun contournement.
#
# Enchaînement, comme dans l'application : cnda_prepare_case(<cas>),
# transition_invoice(…, 'a_facturer'), create_transmission_batch, build_b2_file,
# puis lecture du fichier et de b2_file_preflight. RIEN NE PART : l'envoi reste
# l'affaire de cnda_envoi.sh, après cet aperçu et sur accord.
# =============================================================================
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,17p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" CAS="" TITRE="" CAMPAGNE_COMPTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --cas)    CAS="$2";    shift 2 ;;
    --titre)  TITRE="$2";  shift 2 ;;
    --email)  CAMPAGNE_COMPTE="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" && -n "$CAS" ]] || usage
[[ -n "$TITRE" ]] || TITRE="Flux témoin corrigé — CNDA, cas ${CAS}"

preparer_session "$PROJET"
connecter

# rpc <fonction> <corps JSON> — appel PostgREST sous le jeton de l'utilisateur.
# Retire la ligne de statut rendue par « appeler » et tolère toute réponse 2xx
# (204 sans corps pour une fonction void).
rpc() {
  local r code
  r="$(printf '%s' "$2" | appeler POST "${URL}/rest/v1/rpc/$1" corps)"
  code="$(statut "$r")"
  [[ "$code" == 2?? ]] || echec "$1 : HTTP ${code} — $(corps "$r" | head -c 300)"
  corps "$r"
}

echo "== Construction du cas ${CAS} (rien n'est envoyé)"
INV="$(rpc cnda_prepare_case "$(CAS="$CAS" TITRE="$TITRE" python3 -c 'import json,os;print(json.dumps({"p_case_code":os.environ["CAS"],"p_title":os.environ["TITRE"]}))')")"
INV_ID="$(printf '%s' "$INV" | python3 -c 'import sys,json;d=json.load(sys.stdin);d=d[0] if isinstance(d,list) else d;print(d["id"])')"
echo "   facture préremplie : ${INV_ID}"

rpc transition_invoice "$(INV="$INV_ID" python3 -c 'import json,os;print(json.dumps({"p_invoice_id":os.environ["INV"],"p_new_status":"a_facturer"}))')" >/dev/null
echo "   facture validée (a_facturer)"

BAT="$(rpc create_transmission_batch "$(INV="$INV_ID" python3 -c 'import json,os;print(json.dumps({"p_invoice_ids":[os.environ["INV"]]}))')")"
BAT_ID="$(printf '%s' "$BAT" | python3 -c 'import sys,json;d=json.load(sys.stdin);d=d[0] if isinstance(d,list) else d;print(d["id"])')"
LOT="$(printf '%s' "$BAT" | python3 -c 'import sys,json;d=json.load(sys.stdin);d=d[0] if isinstance(d,list) else d;print(d["number"])')"
echo "   lot créé : ${LOT}"

rpc build_b2_file "$(BAT="$BAT_ID" python3 -c 'import json,os;print(json.dumps({"p_batch_id":os.environ["BAT"]}))')" >/dev/null
echo "   fichier B2 produit"
echo

FILE="$(lire "lecture du fichier" GET "${URL}/rest/v1/transmission_files?batch_id=eq.${BAT_ID}&select=filename,content,sha256,record_count,is_test&order=created_at.desc&limit=1")"
CTRL="$(lire "préflight" POST "${URL}/rest/v1/rpc/b2_file_preflight" "$(BAT="$BAT_ID" python3 -c 'import json,os;print(json.dumps({"p_batch_id":os.environ["BAT"]}))')")"

FILE="$FILE" CTRL="$CTRL" LOT="$LOT" INV_ID="$INV_ID" python3 - <<'PY'
import json, os, hashlib
f = json.loads(os.environ["FILE"]); f = f[0] if isinstance(f, list) else f
content = f["content"]
recs = content.split("\n")
def rec(t): return next((r for r in recs if r[:1] == t and not r.startswith('000') and not r.startswith('999')), "")
def r000(): return next((r for r in recs if r.startswith('000')), "")
def r1():   return next((r for r in recs if r[:1]=='1' and len(r)>=88), "")
def sub(r,a,b): return r[a-1:b]
t000, t1 = r000(), r1()
t5 = next((r for r in recs if r[:1]=='5'), "")
t6 = next((r for r in recs if r[:1]=='6'), "")
# Le contenu est stocké séparé par des sauts de ligne ; le fichier TRANSMIS est
# la concaténation des enregistrements de 128 caractères, sans saut de ligne.
transmis = content.replace("\n", "")
size = len(transmis.encode("latin-1"))
sha = hashlib.sha256(transmis.encode("latin-1")).hexdigest()
print("APERÇU DU FLUX TÉMOIN — rien n'est envoyé")
print(f"  Facture (id)        : {os.environ['INV_ID']}")
print(f"  Lot                 : {os.environ['LOT']}")
print(f"  Fichier             : {f['filename']}")
print(f"  Enregistrements     : {f['record_count']}   (séquence : {','.join(r[:1] if not (r.startswith('000') or r.startswith('999')) else r[:3] for r in recs if r)})")
print(f"  Taille              : {size} octets")
print(f"  SHA-256 (contenu)   : {sha}")
print(f"  Mode test           : {f.get('is_test')}")
print("  En-tête (doit rester conforme au correctif juin 2007) :")
print(f"    Type000[62-65] Norme            = |{sub(t000,62,65)}|")
print(f"    Type1  [70-71] Version norme     = |{sub(t1,70,71)}|")
print(f"    Type1  [79-80] Code norme        = |{sub(t1,79,80)}|")
print(f"    Type1  [81]    Top certification = |{sub(t1,81,81)}|")
print(f"    Type1  [82-87] N° version norme  = |{sub(t1,82,87)}|")
print(f"    Type1  [88]    Unité monétaire   = |{sub(t1,88,88)}|")
print("  Compteurs corrigés :")
print(f"    Type6  [14-17] Nb lignes actes   = |{sub(t6,14,17)}|")
print(f"    Type6  [18-21] Comptab. type 2   = |{sub(t6,18,21)}|")
print(f"    Type5  [39-41] Nb type 4 (tous)  = |{sub(t5,39,41)}|")
ctrl = json.loads(os.environ["CTRL"])
errs = [c for c in ctrl if c.get("severity") == "error"]
print("  Contrôles préflight :", "AUCUNE anomalie bloquante" if not errs else f"{len(errs)} ERREUR(S)")
for c in ctrl:
    print(f"     [{c['severity']}] {c['code']} — {c['message']}")
PY
echo
echo "== Aperçu terminé. RIEN N'A ÉTÉ ENVOYÉ. Envoi éventuel : cnda_envoi.sh, sur accord."
