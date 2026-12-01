#!/usr/bin/env bash
# =============================================================================
# Consigne la confirmation de l'interlocuteur Validation, envoi par envoi.
#
#   ./supabase/scripts/campagne_confirmer.sh --projet <réf.> \
#       --fichier 008 --commentaire "…" [--fichier 005 --commentaire "…" …]
#
# Chaque --commentaire vaut pour le --fichier qui le précède : l'identification
# du fichier B2 (type 000, positions 50-55) désigne l'envoi dans la trace de
# campagne, et POST /campagne/confirmer y pose la confirmation — qui, où, quand,
# ce qui a été constaté. Une confirmation ne se pose qu'une fois.
#
# AUCUN FLUX N'EST ENVOYÉ.
# =============================================================================
set -euo pipefail
# shellcheck source=_campagne_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,14p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" FICHIERS=() COMMENTAIRES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --fichier) FICHIERS+=("$2"); shift 2 ;;
    --commentaire) COMMENTAIRES+=("$2"); shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" && ${#FICHIERS[@]} -gt 0 ]] || usage
[[ ${#FICHIERS[@]} -eq ${#COMMENTAIRES[@]} ]] || echec "un --commentaire par --fichier, dans l'ordre."

preparer_session "$PROJET"
connecter

TRACE="$(appeler GET "${FONCTION}/campagne/trace")"
[[ "$(statut "$TRACE")" == "200" ]] || echec "trace illisible (HTTP $(statut "$TRACE"))."

for i in "${!FICHIERS[@]}"; do
  F="${FICHIERS[$i]}"
  # Le dernier envoi qui porte cette identification de fichier.
  RUN="$(corps "$TRACE" | F="$F" python3 -c 'import sys, json, os
t = [x for x in json.load(sys.stdin)["trace"] if (x.get("identifiant_fichier_b2") or "").strip() == os.environ["F"]]
print(t[-1]["run_id"] if t else "")')"
  [[ -n "$RUN" ]] || echec "aucun envoi du fichier ${F} dans la trace."
  echo "== Fichier ${F} — exécution ${RUN}"
  R="$(RUN="$RUN" COM="${COMMENTAIRES[$i]}" json_depuis_env runId=RUN commentaire=COM \
    | appeler POST "${FONCTION}/campagne/confirmer" corps)"
  if [[ "$(statut "$R")" != "200" ]]; then
    echo "   NON consigné (HTTP $(statut "$R")) : $(corps "$R" | head -c 300)"
    continue
  fi
  corps "$R" | python3 -c 'import sys, json
t = json.load(sys.stdin).get("trace") or {}
print("   %s %s — %s" % (t.get("paragraphe"), t.get("test"), t.get("statut_final")))
print("   confirmation : %s" % t.get("validation_commentaire"))'
done

# Ce que la base a réellement retenu, quelle qu'ait été la réponse ci-dessus.
echo
echo "== État consigné"
TRACE="$(appeler GET "${FONCTION}/campagne/trace")"
corps "$TRACE" | FICHIERS="${FICHIERS[*]}" python3 -c 'import sys, json, os
trace = json.load(sys.stdin)["trace"]
for f in os.environ["FICHIERS"].split():
    t = [x for x in trace if (x.get("identifiant_fichier_b2") or "").strip() == f]
    if not t:
        print("   fichier %s : absent de la trace" % f); continue
    x = t[-1]
    print("   fichier %s  %s %s" % (f, x.get("paragraphe"), x.get("test")))
    print("      statut       : %s" % x.get("statut_final"))
    print("      confirmation : %s" % (x.get("validation_commentaire") or "AUCUNE"))'
echo
echo "== Aucun flux envoyé."
