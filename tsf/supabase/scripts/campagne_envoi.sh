#!/usr/bin/env bash
# =============================================================================
# Aperçu, puis envoi, d'un test de campagne GIE — un lot, un test.
#
#   Aperçu (n'envoie rien) :
#     ./supabase/scripts/campagne_envoi.sh --projet <réf.> --lot <uuid> --test <CODE> [--phase revoque|renvoi]
#
#   Envoi (après lecture de l'aperçu, sur son jeton) :
#     ./supabase/scripts/campagne_envoi.sh --projet <réf.> --lot <uuid> --test <CODE> --envoyer --jeton <jeton>
#
#   Les deux d'un trait (l'aperçu s'affiche, puis ENVOYER est demandé) :
#     ./supabase/scripts/campagne_envoi.sh --projet <réf.> --lot <uuid> --test <CODE> [--phase …] --enchainer
#
# L'aperçu montre ce qui partirait : BAL, fichier, identifiant, compression,
# chiffrement, certificat retenu, en-têtes (dont X-SV_CHIFFREMENT), contrôles.
# Il ne rend un jeton que si tout est prêt. L'envoi exige ce jeton — la
# fonction refuse s'il ne correspond plus à l'état du lot — et, ici, que l'on
# tape ENVOYER : un flux réel part alors vers le frontal du GIE.
# =============================================================================
set -euo pipefail
# shellcheck source=_campagne_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,20p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" LOT="" TEST="" PHASE="" ENVOYER=0 ENCHAINER=0 JETON_APERCU=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --lot) LOT="$2"; shift 2 ;;
    --test) TEST="$2"; shift 2 ;;
    --phase) PHASE="$2"; shift 2 ;;
    --envoyer) ENVOYER=1; shift ;;
    --enchainer) ENCHAINER=1; shift ;;
    --jeton) JETON_APERCU="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" && -n "$LOT" && -n "$TEST" ]] || usage
[[ "$ENVOYER" == "0" || -n "$JETON_APERCU" ]] || echec "l'envoi exige --jeton, rendu par l'aperçu."
[[ "$ENCHAINER" == "0" || ( "$ENVOYER" == "0" && -z "$JETON_APERCU" ) ]] \
  || echec "--enchainer prend le jeton de l'aperçu qu'il vient d'afficher : sans --envoyer ni --jeton."

preparer_session "$PROJET"
connecter

demande() {  # le corps JSON de la demande, sans passer par la ligne de commande
  LOT="$LOT" TEST="$TEST" PHASE="$PHASE" JETON_APERCU="$JETON_APERCU" python3 -c "$(cat <<'PY'
import json, os
d = {"batchId": os.environ["LOT"], "test": os.environ["TEST"]}
if os.environ["PHASE"]:
    d["phase"] = os.environ["PHASE"]
if os.environ["JETON_APERCU"]:
    d["jeton"] = os.environ["JETON_APERCU"]
print(json.dumps(d))
PY
)"
}

if [[ "$ENVOYER" == "0" ]]; then
  echo "== Aperçu ${TEST} — lot ${LOT} (rien n'est envoyé)"
  R="$(demande | appeler POST "${FONCTION}/campagne/apercu" corps)"
  echo "   HTTP $(statut "$R")"
  corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
a = json.load(sys.stdin)
if "erreur" in a:
    print("   erreur :", a["erreur"]); sys.exit(0)
print("   test        : %s — %s %s%s" % (a["test"], a["paragraphe"], a["intitule"],
      "  (phase %s)" % a["phase"] if a.get("phase") else ""))
e = a.get("envoi")
if e:
    c = e.get("certificat") or {}
    print("   BAL         : %s" % e["bal"])
    print("   fichier     : %s   identifiant %s" % (e["fichier"], e["identifiantFichier"]))
    print("   compression : %s   chiffrement : %s   description : %s"
          % ("OUI" if e["compression"] else "NON", "OUI" if e["chiffrement"] else "NON", e["descriptionContenu"]))
    print("   X-SV_CHIFFREMENT : %s" % e["identifiantLogicielChiffrement"])
    if c:
        print("   certificat  : série %s" % c.get("serie"))
        print("                 SHA-256 %s%s" % (c.get("empreinte"), "  (dérogation : %s)" % c["derogation"] if c.get("derogation") else ""))
    print("   en-têtes    :")
    for h in e.get("entetes", []):
        print("      " + h)
print("   contrôles   :")
for k in a.get("controles", []):
    print("      %s %-28s %s" % ("OK " if k["ok"] else "NON", k["controle"], k["detail"]))
print()
if a.get("pret") and a.get("jeton"):
    print("   PRÊT — jeton d'envoi : %s" % a["jeton"])
    print("   Rien n'est parti. L'envoi se fait avec --envoyer --jeton, après votre accord.")
else:
    print("   NON PRÊT — aucun jeton : rien ne peut partir tant qu'un contrôle est rouge.")
PY
)"
  [[ "$ENCHAINER" == "1" ]] || exit 0
  # Le jeton de l'aperçu qui vient de s'afficher, et lui seul.
  JETON_APERCU="$(corps "$R" | python3 -c 'import sys, json
a = json.load(sys.stdin)
print(a.get("jeton") or "" if a.get("pret") else "")')"
  [[ -n "$JETON_APERCU" ]] || echec "aperçu non prêt : rien n'est parti."
  echo
fi

echo "== ENVOI RÉEL ${TEST} — lot ${LOT}"
echo "   Un flux B2 va partir vers le frontal du GIE, sur le jeton de l'aperçu."
read -rp "   Tapez ENVOYER pour confirmer : " CONFIRMATION
[[ "$CONFIRMATION" == "ENVOYER" ]] || echec "non confirmé : rien n'est parti."
R="$(demande | appeler POST "${FONCTION}/campagne/envoi" corps)"
echo "   HTTP $(statut "$R")"
corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
r = json.load(sys.stdin)
if "erreur" in r:
    print("   erreur :", r["erreur"]); sys.exit(0)
print("   envoyé      : %s%s" % ("OUI" if r.get("envoye") else "NON", "  (refus : %s)" % r["refus"] if r.get("refus") else ""))
print("   message     : %s" % r.get("message"))
print("   exécution   : %s" % r.get("executionId"))
print("   journal     : %s" % r.get("journal"))
if r.get("trace"):
    print("   trace       :")
    for k, v in r["trace"].items():
        print("      %-24s %s" % (k, v))
if r.get("envoye"):
    print()
    print("   Le flux est parti. Relever les retours (poll) ; pour les Autres PS, la")
    print("   réussite est l'acceptation constatée par le service Validation.")
PY
)"
