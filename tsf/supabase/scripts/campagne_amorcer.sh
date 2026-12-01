#!/usr/bin/env bash
# =============================================================================
# Amorce la campagne GIE sur un projet Supabase déjà déployé, en une fois :
#
#   1. la société de campagne et son administrateur (complete_registration) ;
#   2. la configuration de campagne (gie_campaign_configure_company, § 2.3) ;
#   3. la sonde du transport : relais SMTP et BAL, authentification seulement ;
#   4. l'état de la campagne, test par test.
#
#   ./supabase/scripts/campagne_amorcer.sh --projet <réf.> \
#       --raison-sociale "…" --siret <14 chiffres> --adresse "…" \
#       --code-postal <5 chiffres> --ville "…" --prenom "…" --nom "…"
#
# AUCUN FLUX N'EST ENVOYÉ : la sonde s'arrête à l'authentification (ni MAIL
# FROM ni RETR). Le compte doit exister dans Auth (Add user, Auto Confirm) ;
# son e-mail et son mot de passe sont demandés à l'écran, le mot de passe sans
# écho. Ni lui ni le jeton de session ne passent en argument de commande, ne
# s'affichent ou ne s'écrivent sur disque. Rejouable : une société déjà créée
# pour ce compte est reprise telle quelle.
#
# Prérequis : la CLI Supabase connectée (supabase login), python3, curl.
# =============================================================================
set -euo pipefail

BAL_PREMIER_TEST="01996@996.01.rss.fr"   # § 0 : réponse du service Validation
NUMERO_EMETTEUR="992521013"
TYPE_DESTINATAIRE="CT"
TYPE_EMETTEUR="TP"

# shellcheck source=_campagne_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/_campagne_session.sh"
usage() { sed -n '2,23p' "${BASH_SOURCE[0]}"; exit 1; }

PROJET="" RAISON="" SIRET="" ADRESSE="" CP="" VILLE="" PRENOM="" NOM=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2" ;;           --raison-sociale) RAISON="$2" ;;
    --siret) SIRET="$2" ;;             --adresse) ADRESSE="$2" ;;
    --code-postal) CP="$2" ;;          --ville) VILLE="$2" ;;
    --prenom) PRENOM="$2" ;;           --nom) NOM="$2" ;;
    *) usage ;;
  esac
  shift 2
done
for v in PROJET RAISON SIRET ADRESSE CP VILLE PRENOM NOM; do
  [[ -n "${!v}" ]] || { echo "Paramètre manquant : ${v}"; usage; }
done
[[ "$SIRET" =~ ^[0-9]{14}$ ]] || echec "le SIRET doit compter 14 chiffres."
[[ "$CP" =~ ^[0-9]{5}$ ]] || echec "le code postal doit compter 5 chiffres."

preparer_session "$PROJET"
connecter

echo "== 1. Société et administrateur"
R="$(RAISON="$RAISON" SIRET="$SIRET" ADRESSE="$ADRESSE" CP="$CP" VILLE="$VILLE" PRENOM="$PRENOM" NOM="$NOM" python3 -c '
import json, os
e = os.environ
print(json.dumps({"p_company_name": e["RAISON"], "p_siret": e["SIRET"], "p_address": e["ADRESSE"],
                  "p_postal_code": e["CP"], "p_city": e["VILLE"], "p_first_name": e["PRENOM"],
                  "p_last_name": e["NOM"], "p_activities": ["taxi"]}))' \
  | appeler POST "${URL}/rest/v1/rpc/complete_registration" corps)"
[[ "$(statut "$R")" == "200" ]] || echec "complete_registration (HTTP $(statut "$R")) : $(corps "$R")"
echo "   société $(corps "$R" | tr -d '"') — ce compte en est l'administrateur"

echo "== 2. Configuration de campagne"
R="$(printf '{"p_bal":"%s","p_ps_number":"%s","p_recipient_type":"%s","p_emitter_type":"%s"}' \
       "$BAL_PREMIER_TEST" "$NUMERO_EMETTEUR" "$TYPE_DESTINATAIRE" "$TYPE_EMETTEUR" \
  | appeler POST "${URL}/rest/v1/rpc/gie_campaign_configure_company" corps)"
[[ "$(statut "$R")" == "200" ]] || echec "gie_campaign_configure_company (HTTP $(statut "$R")) : $(corps "$R")"
corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
c = json.load(sys.stdin)
c = c[0] if isinstance(c, list) else c
for cle in ("name", "am_number", "b2_emitter_type", "b2_recipient_type", "gie_encryption_software_id",
            "b2_software_name", "b2_publisher_name"):
    if cle in c:
        print("   %-28s %s" % (cle, c[cle]))
PY
)"

echo "== 3. Sonde du transport (authentification seulement, aucun envoi)"
R="$(appeler GET "${FONCTION}/campagne/sonde-transport")"
corps "$R" | python3 -c "$(cat <<'PY'
import sys, json
d = json.load(sys.stdin)
if "erreur" in d:
    print("   configuration :", d["erreur"])
for s in ("smtp", "pop3"):
    v = d.get(s)
    if not v:
        continue
    dsn = "  DSN=%s" % v["dsn"] if "dsn" in v else ""
    print("   %-5s %s:%s  joignable=%s  authentifié=%s%s"
          % (s.upper(), v["hote"], v["port"], v["joignable"], v["authentifie"], dsn))
    for e in v.get("etapes", []):
        print("         ", e)
PY
)"
SONDE="$(statut "$R")"

echo "== 4. État de la campagne"
afficher_etat

echo
[[ "$SONDE" == "200" ]] && echo "== Transport : relais et BAL authentifiés depuis Supabase. Aucun flux envoyé." \
  || echo "== Transport : sonde en échec (HTTP ${SONDE}) — voir les étapes ci-dessus. Aucun flux envoyé."
