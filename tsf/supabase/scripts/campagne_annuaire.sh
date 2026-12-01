#!/usr/bin/env bash
# =============================================================================
# Autorités du § 5.3, puis tests 1 (§ 5.5, certificat) et 2 (§ 5.6, liste de
# révocation) de la campagne GIE.
#
#   ./supabase/scripts/campagne_annuaire.sh --projet <réf.> \
#       --ac-racine <fichier.pem> --ac-facturation <fichier.pem> \
#       [--bal 01996@996.01.rss.fr] [--executer]
#
#   1. dépose l'AC racine puis l'AC FACTURATION-TEST (POST /campagne/autorite)
#      et affiche l'empreinte SHA-256 que TSF en calcule, à comparer avec celle
#      que publie le GIE ;
#   2. sans --executer : l'aperçu des deux tests (contrôles, commande
#      ldapsearch de la preuve croisée), sans aucune connexion à l'annuaire ;
#      avec --executer : les deux tests pour de vrai — la fonction interroge
#      l'annuaire depuis Supabase, vérifie, importe et consigne l'exécution ;
#   3. l'état de la campagne.
#
# AUCUN FLUX N'EST ENVOYÉ : l'annuaire se lit, rien n'y est écrit. Les
# autorités viennent de fichiers : ce script n'en connaît aucune valeur.
# =============================================================================
set -euo pipefail
# shellcheck source=_campagne_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,21p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" AC_RACINE="" AC_FACTURATION="" BAL="01996@996.01.rss.fr" EXECUTER=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --ac-racine) AC_RACINE="$2"; shift 2 ;;
    --ac-facturation) AC_FACTURATION="$2"; shift 2 ;;
    --bal) BAL="$2"; shift 2 ;;
    --executer) EXECUTER=1; shift ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" && -n "$AC_RACINE" && -n "$AC_FACTURATION" ]] || usage
for f in "$AC_RACINE" "$AC_FACTURATION"; do
  grep -q "BEGIN CERTIFICATE" "$f" 2>/dev/null || echec "$f n'est pas un certificat PEM lisible."
done

preparer_session "$PROJET"
connecter

echo "== 1. Autorités du § 5.3"
for f in "$AC_RACINE" "$AC_FACTURATION"; do
  R="$(CERT="$(cat "$f")" json_depuis_env certificat=CERT | appeler POST "${FONCTION}/campagne/autorite" corps)"
  [[ "$(statut "$R")" == "200" ]] || echec "dépôt de $(basename "$f") (HTTP $(statut "$R")) : $(corps "$R")"
  corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
a = json.load(sys.stdin)
print("   %s" % a.get("sujet"))
print("      SHA-256 %s  série %s  fin %s%s" % (a.get("empreinte"), a.get("serie"), a.get("fin", "")[:10],
      "  (auto-signée)" if a.get("autoSigne") else ""))
PY
)"
done

for TEST in ANNUAIRE_CERTIFICAT ANNUAIRE_LCR; do
  if [[ "$EXECUTER" == "1" ]]; then
    echo "== 2. Exécution ${TEST}"
    R="$(TEST="$TEST" BAL="$BAL" json_depuis_env test=TEST bal=BAL | appeler POST "${FONCTION}/campagne/annuaire" corps)"
  else
    echo "== 2. Aperçu ${TEST} (aucune connexion)"
    R="$(appeler GET "${FONCTION}/campagne/annuaire?test=${TEST}&bal=${BAL}")"
  fi
  echo "   HTTP $(statut "$R")"
  corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
d = json.load(sys.stdin)
if "erreur" in d:
    print("   erreur :", d["erreur"])
for c in d.get("controles", []) + d.get("manquants", []):
    print("   %s %-32s %s" % ("OK " if c.get("ok") else "NON", c.get("controle"), c.get("detail")))
if "conforme" in d:
    print("   conforme : %s  —  %s" % (d["conforme"], d.get("dn")))
    print("   empreinte retenue : %s" % d.get("empreinte"))
    for v in d.get("valeurs", []):
        print("   · série %s, %s, jusqu'au %s — conforme %s, importé %s"
              % (v.get("serie"), v.get("sujet"), (v.get("fin") or "")[:10], v.get("conforme"), v.get("importe")))
        for k in v.get("constats", []):
            print("       ", k)
    print("   consigné : %s" % d.get("verification"))
if "commandeLdapsearch" in d:
    print("   preuve croisée : %s" % d["commandeLdapsearch"])
PY
)"
done

echo "== 3. État de la campagne"
afficher_etat
echo
echo "== Aucun flux envoyé."
