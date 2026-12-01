#!/usr/bin/env bash
# =============================================================================
# Reprise de lots de campagne GIE par HTTPS, avec la session de l'administrateur.
#
#   ./supabase/scripts/campagne_reprise.sh --projet <réf.> --lot <uuid> [--lot <uuid> …] --motif "…"
#
# Pour chaque lot : repackage_batch (l'ancien lot passe « rejeté », sa facture
# part dans un lot neuf, au rang neuf) puis build_b2_file (le fichier du lot
# neuf). Même effet que campagne_lot.sh --reprendre, mais par l'API REST de
# Supabase : sans accès direct à la base, quand le réseau bloque ses ports.
#
# La base refuse la reprise d'un lot qui n'a pas reçu de message de service :
# c'est aussi la preuve que la relève a bien classé le retour.
#
# AUCUN FLUX N'EST ENVOYÉ.
# =============================================================================
set -euo pipefail
# shellcheck source=_campagne_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,16p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" MOTIF="" LOTS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --lot) LOTS+=("$2"); shift 2 ;;
    --motif) MOTIF="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" && ${#LOTS[@]} -gt 0 ]] || usage
[[ -n "$MOTIF" ]] || echec "--motif est requis : une reprise dit pourquoi."
for l in "${LOTS[@]}"; do
  [[ "$l" =~ ^[0-9a-f-]{36}$ ]] || echec "--lot attend l'identifiant du lot : « ${l} »."
done

preparer_session "$PROJET"
connecter

for LOT in "${LOTS[@]}"; do
  echo "== Reprise du lot ${LOT} (rien n'est envoyé)"
  R="$(LOT="$LOT" MOTIF="$MOTIF" json_depuis_env p_batch_id=LOT p_reason=MOTIF \
    | appeler POST "${URL}/rest/v1/rpc/repackage_batch" corps)"
  [[ "$(statut "$R")" == "200" ]] || echec "reprise refusée (HTTP $(statut "$R")) : $(corps "$R" | head -c 400)"
  NEUF="$(corps "$R" | python3 -c 'import sys, json; print(json.load(sys.stdin)["id"])')"
  echo "   lot neuf     $(corps "$R" | python3 -c 'import sys, json; b = json.load(sys.stdin); print("%s  (%s)" % (b["number"], b["id"]))')"

  R="$(NEUF="$NEUF" json_depuis_env p_batch_id=NEUF | appeler POST "${URL}/rest/v1/rpc/build_b2_file" corps)"
  [[ "$(statut "$R")" == "200" ]] \
    || echec "fichier non produit pour ${NEUF} (HTTP $(statut "$R")) : $(corps "$R" | head -c 400) — relancer build_b2_file sur ce lot."
  corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
f = json.load(sys.stdin)
lignes = f["content"].rstrip("\n").split("\n")
print("   fichier      %s — %s enregistrements" % (f["filename"], f["record_count"]))
print("   type 000     |%s|" % lignes[0])
longueurs = sorted({len(l.encode("utf-8")) for l in lignes})
print("   longueurs    %s octet(s) par enregistrement" % ", ".join(map(str, longueurs)))
PY
)"
done
echo
echo "== Aucun flux envoyé."
