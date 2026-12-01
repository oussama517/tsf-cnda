#!/usr/bin/env bash
# =============================================================================
# Relève des retours de la BAL technique, puis trace de la campagne GIE.
#
#   ./supabase/scripts/campagne_releve.sh --projet <réf.>
#
# POST /poll : la fonction relève la BAL en POP3S (UIDL, SANS suppression),
# enregistre chaque retour brut, le classe (avis de remise, message de service
# et son code, RSP) et le rattache à son lot par In-Reply-To. Un retour déjà
# importé est reconnu à son empreinte : la relève se rejoue sans doublon.
# Puis GET /campagne/trace : le statut de chaque test exécuté.
#
# AUCUN FLUX N'EST ENVOYÉ.
# =============================================================================
set -euo pipefail
# shellcheck source=_campagne_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,13p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" ]] || usage

preparer_session "$PROJET"
connecter

echo "== Relève de la BAL technique (rien n'est supprimé)"
R="$(printf '{}' | appeler POST "${FONCTION}/poll" corps)"
echo "   HTTP $(statut "$R")"
corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
d = json.load(sys.stdin)
if "erreur" in d:
    print("   erreur :", d["erreur"]); sys.exit(0)
print("   %s message(s) relevé(s)" % d.get("releves", 0))
for r in d.get("retours", []):
    print("   · %s  référence %s" % (r.get("nature"), r.get("reference") or "-"))
    a = r.get("analyse")
    if isinstance(a, list):
        a = a[0] if a else {}
    # L'essentiel seulement : le brut et les en-têtes restent en base.
    if isinstance(a, dict):
        for k in ("filename", "in_reply_to", "batch_id", "received_at", "parse_error_message"):
            if a.get(k):
                print("       %-22s %s" % (k, a[k]))
PY
)"

echo "== Trace de la campagne"
R="$(appeler GET "${FONCTION}/campagne/trace")"
corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
d = json.load(sys.stdin)
for t in d.get("trace", []):
    print("   %s. %-9s %-20s fichier %s — %s" % (t.get("ordre"), t.get("paragraphe"), t.get("test"),
          t.get("identifiant_fichier_b2") or "-", t.get("statut_final")))
    if t.get("message_service_code"):
        print("        message de service %s reçu le %s" % (t["message_service_code"], t.get("message_service_recu_le")))
PY
)"
echo
echo "== Aucun flux envoyé."
