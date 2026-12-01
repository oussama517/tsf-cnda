#!/usr/bin/env bash
# =============================================================================
# Définit le nouveau mot de passe d'un compte Supabase à partir du lien de
# réinitialisation reçu par e-mail, quand ce lien renvoie vers une page qui ne
# sait pas le traiter (ici : investhk.fr).
#
#   ~/Developer/tsf-hors-git/definir_mot_de_passe.sh
#
# NE CLIQUEZ PAS le lien du mail : faites « copier l'adresse du lien » et collez-la ici
# (un clic consomme le lien et le renvoie vers investhk.fr). À défaut, l'adresse
# affichée après le clic, du type
#   https://investhk.fr/#access_token=...&type=recovery
# Ce script lit cette adresse (ou le seul access_token) et le nouveau mot de
# passe SANS ÉCHO : ni l'un ni l'autre ne s'affiche, ne passe en argument ou
# ne s'écrit sur le disque. Le jeton dure environ une heure.
# =============================================================================
set -euo pipefail

XCCONFIG="${XCCONFIG:-$HOME/Developer/tsf/TSF/Config/Development.xcconfig}"
[[ -f "$XCCONFIG" ]] || { echo "ÉCHEC : $XCCONFIG introuvable" >&2; exit 1; }

# L'URL s'écrit https:/$()/hôte dans un xcconfig : « $() » y sépare les deux « / ».
URL="$(sed -n 's/^SUPABASE_URL *= *//p' "$XCCONFIG" | head -1 | sed 's/\$()//g')"
CLE="$(sed -n 's/^SUPABASE_ANON_KEY *= *//p' "$XCCONFIG" | head -1)"
[[ -n "$URL" && -n "$CLE" ]] || { echo "ÉCHEC : configuration Supabase incomplète" >&2; exit 1; }

echo "Projet : ${URL#https://}"
read -rsp "Collez le lien du mail SANS le cliquer (sans écho), puis Entrée : " LIEN; echo
read -rsp "Nouveau mot de passe (sans écho, 8 caractères au moins) : " MDP; echo
read -rsp "Confirmez le mot de passe : " MDP2; echo
[[ "$MDP" == "$MDP2" ]] || { echo "ÉCHEC : les deux mots de passe diffèrent" >&2; exit 1; }
[[ ${#MDP} -ge 8 ]] || { echo "ÉCHEC : 8 caractères au moins" >&2; exit 1; }

URL="$URL" CLE="$CLE" LIEN="$LIEN" MDP="$MDP" python3 -I - <<'PY'
import json, os, re, sys, urllib.error, urllib.request

lien = os.environ["LIEN"].strip()

# Lien du mail (…/auth/v1/verify?token=…) : on l'appelle sans suivre la redirection vers
# investhk.fr, dont l'adresse porte le jeton ; le navigateur, lui, la fait suivre et l'efface.
if "/auth/v1/verify" in lien:
    class SansSuite(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k):
            return None
    try:
        urllib.request.build_opener(SansSuite).open(lien, timeout=30)
        sys.exit("ÉCHEC : le serveur n'a pas redirigé ; le lien est peut-être déjà utilisé")
    except urllib.error.HTTPError as e:
        lien = e.headers.get("Location", "")
        if "access_token=" not in lien:
            sys.exit("ÉCHEC : lien expiré ou déjà utilisé — redemandez-en un et ne le cliquez pas")

m = re.search(r"access_token=([^&\s]+)", lien)
jeton = m.group(1) if m else lien.strip()
if jeton.count(".") != 2:
    sys.exit("ÉCHEC : aucun access_token reconnu dans ce que vous avez collé")

req = urllib.request.Request(
    os.environ["URL"] + "/auth/v1/user",
    data=json.dumps({"password": os.environ["MDP"]}).encode(),
    method="PUT",
    headers={"apikey": os.environ["CLE"], "Authorization": "Bearer " + jeton,
             "Content-Type": "application/json"})
try:
    with urllib.request.urlopen(req, timeout=30) as r:
        corps = json.load(r)
    print("Mot de passe défini pour", corps.get("email", "le compte"), "— connectez-vous avec.")
except urllib.error.HTTPError as e:
    detail = e.read().decode()[:300]
    sys.exit(f"ÉCHEC (HTTP {e.code}) : {detail}\nLe lien a peut-être expiré : redemandez-en un.")
PY
