#!/usr/bin/env bash
# =============================================================================
# Tests de connectivité du transport HK INVEST — NON DESTRUCTIFS.
#
#   ./scripts/tests_connectivite.sh <phase>
#
#   dns             depuis n'importe où : A, MX, PTR, SPF, DKIM, DMARC, MX du RSV
#   serveur         sur le serveur : configurations, services, ports en écoute
#   rsv             sur le serveur : joindre le MX du RSV, EHLO, STARTTLS, QUIT
#   entrant         depuis l'extérieur : 25, 465, 995 joignables, certificat
#   authentification depuis l'extérieur : AUTH sur 465 puis QUIT ; POP3 jusqu'à STAT
#
# AUCUNE phase n'émet MAIL FROM, RCPT TO ni DATA, ni RETR ni DELE : aucun
# message n'est déposé, aucun n'est retiré de la BAL. Aucun flux B2 ne part.
# =============================================================================
set -uo pipefail

ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
set -a; source "${ICI}/variables.env"; set +a

ok() { printf '  OK   %s\n' "$*"; }
ko() { printf '  NON  %s\n' "$*"; ECHECS=$((ECHECS + 1)); }
ECHECS=0

phase_dns() {
  echo "== DNS"
  local a mx ptr spf dkim dmarc
  a="$(dig +short A "$HOTE_MX")"
  [[ "$a" == "$IPV4" ]] && ok "A ${HOTE_MX} = ${a}" || ko "A ${HOTE_MX} = « ${a} », attendu ${IPV4}"
  mx="$(dig +short MX "$DOMAINE_B2")"
  if [[ -z "$mx" && "$HOTE_MX" == "$DOMAINE_B2" ]]; then
    [[ "$a" == "$IPV4" ]] && ok "pas de MX : le courrier pour ${DOMAINE_B2} arrive par son A (RFC 5321 § 5.1)" \
      || ko "ni MX ni A correct pour ${DOMAINE_B2}"
  else
    [[ "$mx" == *"${HOTE_MX}." ]] && ok "MX ${DOMAINE_B2} = ${mx}" || ko "MX ${DOMAINE_B2} = « ${mx} », attendu 10 ${HOTE_MX}."
  fi
  ptr="$(dig +short -x "$IPV4")"
  [[ "$ptr" == "${HOTE_MX}." ]] && ok "PTR ${IPV4} = ${ptr}" || ko "PTR ${IPV4} = « ${ptr} », attendu ${HOTE_MX}. (à demander à l'hébergeur)"
  if [[ "${SIGNATURE_DKIM:-oui}" == "non" ]]; then
    echo "   SPF, DKIM, DMARC non vérifiés : la zone de ${DOMAINE_B2} n'est pas à HK INVEST (SIGNATURE_DKIM=non)."
  else
    spf="$(dig +short TXT "$DOMAINE_B2" | grep -i 'v=spf1')"
    [[ "$spf" == *"ip4:${IPV4}"* ]] && ok "SPF ${DOMAINE_B2} : ${spf}" || ko "SPF ${DOMAINE_B2} absent ou sans ip4:${IPV4}"
    dkim="$(dig +short TXT "${SELECTEUR_DKIM}._domainkey.${DOMAINE_B2}")"
    [[ "$dkim" == *"v=DKIM1"* ]] && ok "DKIM ${SELECTEUR_DKIM}._domainkey publié" || ko "DKIM ${SELECTEUR_DKIM}._domainkey.${DOMAINE_B2} absent"
    dmarc="$(dig +short TXT "_dmarc.${DOMAINE_B2}")"
    [[ "$dmarc" == *"v=DMARC1"* ]] && ok "DMARC : ${dmarc}" || ko "DMARC _dmarc.${DOMAINE_B2} absent"
  fi
  echo "   MX du RSV pour le frontal VL :"
  for d in 996.01.rss.fr 997.02.rss.fr; do
    echo "     ${d} → $(dig +short MX "$d") → $(dig +short A "$(dig +short MX "$d" | awk '{print $2}')")"
  done
}

phase_serveur() {
  echo "== Serveur (à lancer sur le serveur)"
  postfix check 2>&1 && ok "postfix check" || ko "postfix check"
  doveconf -n >/dev/null 2>&1 && ok "doveconf -n" || ko "doveconf -n"
  local services=(postfix dovecot nftables fail2ban chrony)
  if [[ "${SIGNATURE_DKIM:-oui}" == "oui" ]]; then
    services+=(opendkim)
    opendkim-testkey -d "$DOMAINE_B2" -s "$SELECTEUR_DKIM" -vvv 2>&1 | grep -qi "key OK" \
      && ok "opendkim-testkey : clé publiée conforme à la clé privée" || ko "opendkim-testkey (DNS publié ? clé identique ?)"
  fi
  for s in "${services[@]}"; do
    systemctl is-active --quiet "$s" && ok "service ${s} actif" || ko "service ${s} inactif"
  done
  for p in 25 465 995; do
    ss -ltn "sport = :${p}" | grep -q LISTEN && ok "écoute sur ${p}" || ko "rien n'écoute sur ${p}"
  done
  postconf -h smtp_helo_name myhostname | sed 's/^/     /'
}

phase_rsv() {
  echo "== MX du RSV (à lancer sur le serveur) — EHLO puis QUIT, aucun MAIL FROM"
  local mx
  mx="$(dig +short MX 996.01.rss.fr | awk '{print $2}' | sed 's/\.$//')"
  nc -vz -w 10 "$mx" 25 2>&1 | tail -1
  echo "   Extensions annoncées par ${mx} :"
  swaks --server "$mx" --port 25 --ehlo "$HOTE_MX" --quit-after EHLO 2>&1 | sed -n 's/^<-  *250[- ]/     /p'
  echo "   STARTTLS (si proposé) :"
  swaks --server "$mx" --port 25 --ehlo "$HOTE_MX" --tls --quit-after TLS 2>&1 | grep -E "TLS started|STARTTLS|Protocol|Cipher|failed" | sed 's/^/     /'
}

phase_entrant() {
  echo "== Entrant (à lancer depuis un poste extérieur au serveur)"
  for p in 25 465 995; do
    nc -z -w 10 "$HOTE_MX" "$p" 2>/dev/null && ok "${HOTE_MX}:${p} joignable" || ko "${HOTE_MX}:${p} injoignable"
  done
  echo | openssl s_client -connect "${HOTE_MX}:465" -servername "$HOTE_MX" 2>/dev/null \
    | openssl x509 -noout -subject -enddate 2>/dev/null | sed 's/^/     465 : /'
  printf 'QUIT\r\n' | openssl s_client -connect "${HOTE_MX}:995" -servername "$HOTE_MX" -quiet 2>/dev/null \
    | head -1 | sed 's/^/     995 : /'
}

# Comme TSF : TLS implicite sur 465 puis AUTH, et POP3S sur 995 jusqu'à STAT.
# Le mot de passe est lu sans écho, jamais passé en argument ni affiché :
# openssl -quiet ne recopie pas ce qu'on lui envoie.
phase_authentification() {
  echo "== Authentification — AUTH puis QUIT sur 465 ; USER, PASS, STAT, QUIT sur 995"
  local compte="${EMETTEUR}@${DOMAINE_B2}" mdp jeton sortie
  read -rsp "   Mot de passe de ${compte} : " mdp; echo
  jeton="$(printf '\0%s\0%s' "$compte" "$mdp" | base64 -w0)"
  sortie="$({ sleep 2; printf 'EHLO %s\r\n' "$HOTE_MX"; sleep 1; printf 'AUTH PLAIN %s\r\n' "$jeton"
              sleep 2; printf 'QUIT\r\n'; sleep 1; } \
    | openssl s_client -connect "${HOTE_MX}:465" -servername "$HOTE_MX" -quiet 2>/dev/null | tr -d '\r')"
  grep -E '^(235|535|454)' <<<"$sortie" | sed 's/^/     465 <- /'
  grep -q '^235' <<<"$sortie" && ok "SMTP 465 : authentification acceptée" \
    || ko "SMTP 465 : authentification refusée ou sans réponse"
  sortie="$({ sleep 2; printf 'USER %s\r\n' "$compte"; sleep 1; printf 'PASS %s\r\n' "$mdp"
              sleep 2; printf 'STAT\r\n'; sleep 1; printf 'QUIT\r\n'; sleep 1; } \
    | openssl s_client -connect "${HOTE_MX}:995" -servername "$HOTE_MX" -quiet 2>/dev/null | tr -d '\r')"
  unset mdp jeton
  sed 's/^/     995 <- /' <<<"$sortie"
  grep -qE '^\+OK [0-9]+ [0-9]+$' <<<"$sortie" && ok "POP3 995 : connecté, STAT lu (aucun RETR, aucun DELE)" \
    || ko "POP3 995 : connexion refusée ou sans réponse"
}

case "${1:-}" in
  dns) phase_dns ;;
  serveur) phase_serveur ;;
  rsv) phase_rsv ;;
  entrant) phase_entrant ;;
  authentification) phase_authentification ;;
  *) sed -n '2,17p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac

echo
[[ $ECHECS -eq 0 ]] && echo "== Aucun échec" || echo "== ${ECHECS} échec(s)"
exit $(( ECHECS > 0 ))
