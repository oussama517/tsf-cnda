# =============================================================================
# Session de campagne, partagée par les scripts campagne_*.sh : clé anonyme,
# connexion d'un compte de la société de campagne, appels à l'API et à la
# fonction « teletransmission ».
#
# Le mot de passe est lu sans écho ; ni lui ni le jeton de session ne passent en
# argument de commande, ne s'affichent ou ne s'écrivent sur disque : les
# en-têtes transitent par un descripteur éphémère.
# =============================================================================

echec() { printf '\nÉCHEC : %s\n' "$*" >&2; exit 1; }

# preparer_session <réf. du projet>
preparer_session() {
  URL="https://$1.supabase.co"
  FONCTION="${URL}/functions/v1/teletransmission"
  # La clé anonyme est publique (elle est embarquée dans l'application) ; on la
  # relit par la CLI plutôt que de la recopier nulle part.
  CLE="$(supabase projects api-keys --project-ref "$1" -o json 2>/dev/null </dev/null | python3 -c '
import sys, json
raw = sys.stdin.read()
cles = json.loads(raw[raw.index("["):raw.rindex("]") + 1])
print(next(k["api_key"] for k in cles if k.get("name") == "anon"))')" \
    || echec "clé anonyme introuvable : la CLI est-elle connectée (supabase login) ?"
  JETON=""
}

# appeler <méthode> <url> [corps] — le corps JSON arrive sur l'entrée standard.
# Rend le corps de la réponse, puis le code HTTP sur la dernière ligne.
appeler() {
  curl -sS -X "$1" "$2" -w '\n%{http_code}' \
    -H @<(printf 'apikey: %s\nAuthorization: Bearer %s\nContent-Type: application/json\n' "$CLE" "${JETON:-$CLE}") \
    ${3:+--data-binary @-}
}
corps() { sed '$d' <<<"$1"; }
statut() { tail -n1 <<<"$1"; }

# lire <étiquette> <méthode> <url> [corps JSON] — l'appel doit rendre 200,
# sinon le script s'arrête : rien ne se décide sur une lecture incomplète.
lire() {
  local r
  if [[ $# -ge 4 ]]; then
    r="$(printf '%s' "$4" | appeler "$2" "$3" corps)"
  else
    r="$(appeler "$2" "$3")"
  fi
  [[ "$(statut "$r")" == "200" ]] || echec "$1 : HTTP $(statut "$r") — $(corps "$r" | head -c 300)"
  corps "$r"
}

# relever_et_archiver <depuis ISO> <dossier d'archive> — importe les retours
# reçus depuis la borne (ce qui précède reste dans la BAL, non importé), puis
# copie chaque brut importé en local, empreinte vérifiée. La BAL n'est pas vidée.
relever_et_archiver() {
  local DEPUIS="$1" ARCHIVE="$2" IMPORT IDS BRUTS
  echo "== Import des retours reçus depuis ${DEPUIS}"
  # « lire » ne s'arrête que dans la substitution : l'échec se propage ici,
  # sinon une relève tombée (réseau, DNS) passerait pour faite.
  IMPORT="$(lire "relève" POST "${FONCTION}/poll" "$(DEPUIS="$DEPUIS" json_depuis_env depuis=DEPUIS)")" || return 1
  # L'affichage va sur la sortie d'erreur ; seuls les identifiants sont capturés.
  IDS="$(IMPORT="$IMPORT" python3 - <<'PY'
import json, os, sys
d = json.loads(os.environ["IMPORT"])
print(f"   {d['releves']} retour(s) importé(s), {len(d.get('ecartes', []))} laissé(s) dans la BAL", file=sys.stderr)
for r in d["retours"]:
    a = r.get("analyse")
    a = (a[0] if a else {}) if isinstance(a, list) else (a or {})
    print(f"   · {r['nature']:<18} référence {r.get('reference') or '-':<10} retour {r['returnFileId']}"
          + (f"  analyse : {a.get('parse_error_code')}" if a.get("parse_error_code") else ""), file=sys.stderr)
print(",".join(r["returnFileId"] for r in d["retours"]))
PY
)" || return 1

  if [[ -n "$IDS" ]]; then
    echo "== Copie locale du brut : ${ARCHIVE}"
    BRUTS="$(lire "lecture des retours" GET "${URL}/rest/v1/return_files?select=id,filename,content,sha256,received_at&id=in.(${IDS})")" || return 1
    mkdir -p "$ARCHIVE"
    BRUTS="$BRUTS" ARCHIVE="$ARCHIVE" python3 - <<'PY'
import hashlib, json, os, re
for r in json.loads(os.environ["BRUTS"]):
    calcule = hashlib.sha256(r["content"].encode("utf-8")).hexdigest()
    nom = f"{r['received_at'][:19].replace(':', '')}_{r['sha256'][:12]}_{re.sub(r'[^A-Za-z0-9._-]', '_', r['filename'])}"
    chemin = os.path.join(os.environ["ARCHIVE"], nom)
    with open(chemin, "w", encoding="utf-8", newline="") as f:
        f.write(r["content"])
    etat = "empreinte conforme" if calcule == r["sha256"] else f"EMPREINTE DIFFÉRENTE ({calcule})"
    print(f"   {nom} — {etat}")
PY
  fi
}

# Écrit un objet JSON dont les valeurs viennent de l'environnement, sans les
# faire passer en argument : json_depuis_env CLE1=VAR1 CLE2=VAR2 …
json_depuis_env() {
  python3 -c '
import json, os, sys
print(json.dumps({c: os.environ[v] for c, v in (a.split("=", 1) for a in sys.argv[1:])}))' "$@"
}

# connecter — demande l'e-mail et le mot de passe, ouvre la session.
connecter() {
  echo "== Connexion au projet ${URL#https://}"
  # Session transmise par le veilleur de campagne (cnda_campagne.sh) : le jeton
  # arrive par l'environnement du processus parent, jamais en argument, et
  # aucun mot de passe n'est redemandé.
  if [[ -n "${CAMPAGNE_JETON:-}" ]]; then
    JETON="$CAMPAGNE_JETON"
    echo "   session du veilleur reprise"
    return
  fi
  # Un script peut nommer le compte d'avance (l'e-mail n'est pas un secret) :
  # seul le mot de passe se saisit alors.
  if [[ -n "${CAMPAGNE_COMPTE:-}" ]]; then
    EMAIL="$CAMPAGNE_COMPTE"
    echo "   E-mail du compte : ${EMAIL}"
  else
    read -rp "   E-mail du compte administrateur : " EMAIL
  fi
  read -rsp "   Mot de passe (sans écho) : " MDP; echo
  local r
  r="$(EMAIL="$EMAIL" MDP="$MDP" json_depuis_env email=EMAIL password=MDP \
    | appeler POST "${URL}/auth/v1/token?grant_type=password" corps)"
  unset MDP
  [[ "$(statut "$r")" == "200" ]] || echec "connexion refusée (HTTP $(statut "$r")) : $(corps "$r" | head -c 300)"
  { read -r JETON; read -r RENOUV; } < <(corps "$r" | python3 -c '
import sys, json
d = json.load(sys.stdin)
print(d["access_token"]); print(d.get("refresh_token", ""))')
  echo "   connecté"
}

# renouveler — prolonge la session avant l'expiration du jeton, par le jeton de
# renouvellement reçu à la connexion. Rien ne s'écrit sur disque.
# Serveur injoignable (HTTP 000 : réseau, DNS) ou en erreur (5xx) : la session
# en cours est gardée et la fonction rend 2, pour un nouvel essai. Un refus
# (jeton de renouvellement rejeté) arrête le script.
renouveler() {
  [[ -n "${RENOUV:-}" ]] || echec "aucun jeton de renouvellement : la session ne peut pas être prolongée"
  local r code ancien="$JETON"
  JETON=""
  r="$(RENOUV="$RENOUV" json_depuis_env refresh_token=RENOUV \
    | appeler POST "${URL}/auth/v1/token?grant_type=refresh_token" corps 2>/dev/null)"
  code="$(statut "$r")"
  if [[ "$code" != "200" ]]; then
    JETON="$ancien"
    [[ "$code" == "000" || "$code" == 5?? ]] && return 2
    echec "renouvellement de session refusé (HTTP ${code})"
  fi
  { read -r JETON; read -r RENOUV; } < <(corps "$r" | python3 -c '
import sys, json
d = json.load(sys.stdin)
print(d["access_token"]); print(d.get("refresh_token", ""))')
}

# afficher_etat — l'état de la campagne, test par test.
afficher_etat() {
  local r
  r="$(appeler GET "${FONCTION}/campagne/etat")"
  corps "$r" | python3 -c "$(cat <<'PY'
import sys, json
d = json.load(sys.stdin)
for t in d.get("tests", []):
    manque = ", ".join(t.get("parametres_manquants") or []) or "-"
    etat = "exécutable" if t["executable"] else "non prêt  "
    print("   %2s. %-10s %s  manque : %s" % (t["ordre"], t["paragraphe"], etat, manque))
PY
)"
}
