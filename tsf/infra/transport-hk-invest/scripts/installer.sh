#!/usr/bin/env bash
# =============================================================================
# Serveur de transport HK INVEST — installation par étapes.
#
#   sudo ./scripts/installer.sh <étape>
#
#   verifier      variables.env complet, système Debian/Ubuntu, DNS du RSV relu
#   paquets       Postfix, Dovecot (POP3, LMTP), OpenDKIM, certbot, nftables,
#                 fail2ban, outils de test
#   certificat    certificat Let's Encrypt de ${HOTE_MX} (l'A doit exister, port 80 ouvert)
#   configurer    rend et installe les modèles ; sauvegarde tout fichier remplacé
#   bal           crée la BAL technique et postmaster ; mots de passe demandés,
#                 seule l'empreinte SHA512-CRYPT est écrite
#   dkim          clé DKIM 2048 bits ; imprime l'enregistrement DNS à publier
#   pare-feu      installe les règles nftables (VÉRIFIEZ ADMIN_SSH_CIDR avant)
#   demarrer      active et redémarre les services
#
# Chaque étape se rejoue sans dommage : rien n'est supprimé, tout fichier
# existant est copié en « .avant-tsf.<date> » avant d'être remplacé.
#
# CE SCRIPT N'ENVOIE AUCUN MESSAGE. Les tests sont dans tests_connectivite.sh.
# =============================================================================
set -euo pipefail

ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VARIABLES="${ICI}/variables.env"
HORODATAGE="$(date +%Y%m%d%H%M%S)"
LISTE_SUBST='${DOMAINE_B2} ${HOTE_MX} ${IPV4} ${EMETTEUR} ${SELECTEUR_DKIM} ${ADMIN_SSH_CIDR} ${RSV_MX_IPV4} ${RSV_EMETTEURS}'

dire() { printf '\n== %s\n' "$*"; }
echec() { printf 'ÉCHEC : %s\n' "$*" >&2; exit 1; }

charger() {
  [[ -f "$VARIABLES" ]] || echec "copier variables.env.exemple en variables.env et le compléter."
  # shellcheck disable=SC1090
  set -a; source "$VARIABLES"; set +a
  local v
  for v in DOMAINE_B2 HOTE_MX IPV4 EMETTEUR SELECTEUR_DKIM SIGNATURE_DKIM ADMIN_SSH_CIDR ADMIN_EMAIL RSV_MX_IPV4 RSV_EMETTEURS; do
    [[ -n "${!v:-}" ]] || echec "$v est vide dans variables.env."
    [[ "${!v}" != *"<"* ]] || echec "$v porte encore un exemple (« ${!v} »)."
  done
  # Égaux quand, faute de domaine propre, la BAL prend le nom de l'instance.
  [[ "$HOTE_MX" == "$DOMAINE_B2" || "$HOTE_MX" == *".${DOMAINE_B2}" ]] \
    || echec "HOTE_MX doit être ${DOMAINE_B2} ou un nom de ce domaine."
  [[ "$SIGNATURE_DKIM" == "oui" || "$SIGNATURE_DKIM" == "non" ]] || echec "SIGNATURE_DKIM vaut « oui » ou « non »."
  [[ "$EMETTEUR" =~ ^[0-9]{9}$ ]] || echec "EMETTEUR doit être un numéro à neuf chiffres."
}

# Écrit un fichier rendu depuis un modèle, après sauvegarde de l'existant.
poser() {
  local modele="$1" cible="$2" mode="${3:-0644}"
  if [[ -f "$cible" ]]; then cp -a "$cible" "${cible}.avant-tsf.${HORODATAGE}"; fi
  envsubst "$LISTE_SUBST" < "$modele" > "${cible}.nouveau"
  install -m "$mode" "${cible}.nouveau" "$cible"
  rm -f "${cible}.nouveau"
  echo "  posé : $cible"
}

etape_verifier() {
  charger
  dire "Système"
  . /etc/os-release
  [[ "${ID}" == "debian" || "${ID}" == "ubuntu" ]] || echec "Debian 12 ou Ubuntu 24.04 attendu, trouvé ${PRETTY_NAME}."
  echo "  ${PRETTY_NAME}"
  dire "MX du RSV, relu par DNS"
  local mx ip
  mx="$(dig +short MX 996.01.rss.fr | awk '{print $2}' | sed 's/\.$//')"
  ip="$(dig +short A "$mx" | head -1)"
  echo "  996.01.rss.fr → ${mx} → ${ip}"
  [[ "$ip" == "$RSV_MX_IPV4" ]] || echo "  ATTENTION : RSV_MX_IPV4 (${RSV_MX_IPV4}) diffère du DNS (${ip}) : corriger variables.env avant « pare-feu »."
  dire "Variables"
  echo "  BAL technique : ${EMETTEUR}@${DOMAINE_B2}  —  serveur : ${HOTE_MX} (${IPV4})"
}

etape_paquets() {
  charger
  dire "Paquets"
  export DEBIAN_FRONTEND=noninteractive
  echo "postfix postfix/main_mailer_type select No configuration" | debconf-set-selections
  echo "postfix postfix/mailname string ${HOTE_MX}" | debconf-set-selections
  apt-get update
  apt-get install -y --no-install-recommends \
    postfix \
    dovecot-core dovecot-pop3d dovecot-lmtpd \
    opendkim opendkim-tools \
    certbot \
    nftables fail2ban python3-systemd \
    unattended-upgrades chrony \
    ca-certificates dns-root-data gettext-base \
    dnsutils netcat-openbsd openssl swaks libnet-ssleay-perl ldap-utils
}

etape_certificat() {
  charger
  dire "Certificat TLS de ${HOTE_MX}"
  echo "  Let's Encrypt vous demande d'accepter ses conditions : la commande est à lancer vous-même."
  echo "  certbot certonly --standalone --preferred-challenges http -d ${HOTE_MX} -m ${ADMIN_EMAIL} --no-eff-email"
  install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
  cat > /etc/letsencrypt/renewal-hooks/deploy/recharger-messagerie.sh <<'CROCHET'
#!/bin/sh
# Après chaque renouvellement : Postfix et Dovecot relisent le certificat.
systemctl reload postfix dovecot
CROCHET
  chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/recharger-messagerie.sh
  echo "  crochet de renouvellement posé."
}

etape_configurer() {
  charger
  [[ -f "/etc/letsencrypt/live/${HOTE_MX}/fullchain.pem" ]] || echec "certificat absent : étape « certificat » d'abord."

  dire "Compte vmail (uid 5000) et répertoire des boîtes"
  if ! id vmail >/dev/null 2>&1; then
    getent passwd 5000 >/dev/null && echec "l'uid 5000 est pris : adapter first_valid_uid dans le modèle Dovecot."
    useradd --system --uid 5000 --user-group --home-dir /var/vmail --shell /usr/sbin/nologin vmail
  fi
  install -d -o vmail -g vmail -m 0750 "/var/vmail/${DOMAINE_B2}"

  dire "Postfix"
  poser "${ICI}/postfix/main.cf.modele" /etc/postfix/main.cf
  if [[ "$SIGNATURE_DKIM" == "non" ]]; then
    postconf -X smtpd_milters non_smtpd_milters milter_default_action milter_protocol
    echo "  SIGNATURE_DKIM=non : Postfix sans OpenDKIM"
  fi
  poser "${ICI}/postfix/bal_techniques.modele" /etc/postfix/bal_techniques
  poser "${ICI}/postfix/expediteurs_autorises.modele" /etc/postfix/expediteurs_autorises
  poser "${ICI}/postfix/alias_b2.modele" /etc/postfix/alias_b2
  install -m 0644 "${ICI}/postfix/destinataires_rss.regexp" /etc/postfix/destinataires_rss.regexp
  if ! grep -q '^smtps[[:space:]]' /etc/postfix/master.cf; then
    cp -a /etc/postfix/master.cf "/etc/postfix/master.cf.avant-tsf.${HORODATAGE}"
    grep -v '^#' "${ICI}/postfix/master.cf.ajout" >> /etc/postfix/master.cf
    echo "  service smtps (465) ajouté à master.cf"
  else
    echo "  master.cf porte déjà un service smtps : laissé tel quel, à comparer avec master.cf.ajout."
  fi
  postfix check

  dire "Dovecot"
  poser "${ICI}/dovecot/99-bal-technique.conf.modele" /etc/dovecot/conf.d/99-bal-technique.conf
  # Aucun compte Unix ne doit pouvoir ouvrir une boîte : on retire l'authentification système.
  if grep -q '^!include auth-system.conf.ext' /etc/dovecot/conf.d/10-auth.conf; then
    cp -a /etc/dovecot/conf.d/10-auth.conf "/etc/dovecot/conf.d/10-auth.conf.avant-tsf.${HORODATAGE}"
    sed -i 's/^!include auth-system.conf.ext/#!include auth-system.conf.ext/' /etc/dovecot/conf.d/10-auth.conf
    echo "  authentification système désactivée"
  fi
  touch /etc/dovecot/bal_techniques.passwd
  chown root:dovecot /etc/dovecot/bal_techniques.passwd
  chmod 0640 /etc/dovecot/bal_techniques.passwd
  doveconf -n >/dev/null && echo "  doveconf : configuration lisible"

  dire "OpenDKIM"
  if [[ "$SIGNATURE_DKIM" == "oui" ]]; then
    configurer_opendkim
  else
    systemctl disable --now opendkim >/dev/null 2>&1 || true
    echo "  non configuré (SIGNATURE_DKIM=non)"
  fi

  dire "fail2ban"
  install -m 0644 "${ICI}/fail2ban/transport-hk-invest.local" /etc/fail2ban/jail.d/transport-hk-invest.local
}

configurer_opendkim() {
  install -d -o opendkim -g opendkim -m 0750 /etc/opendkim "/etc/opendkim/keys/${DOMAINE_B2}"
  poser "${ICI}/opendkim/opendkim.conf.modele" /etc/opendkim.conf
  poser "${ICI}/opendkim/KeyTable.modele" /etc/opendkim/KeyTable
  poser "${ICI}/opendkim/SigningTable.modele" /etc/opendkim/SigningTable
  install -m 0644 "${ICI}/opendkim/TrustedHosts" /etc/opendkim/TrustedHosts
  if [[ -f /etc/default/opendkim ]]; then
    cp -a /etc/default/opendkim "/etc/default/opendkim.avant-tsf.${HORODATAGE}"
    sed -i 's|^SOCKET=.*|SOCKET=inet:8891@127.0.0.1|' /etc/default/opendkim
    grep -q '^SOCKET=' /etc/default/opendkim || echo 'SOCKET=inet:8891@127.0.0.1' >> /etc/default/opendkim
    if [[ -x /lib/opendkim/opendkim.service.generate ]]; then
      /lib/opendkim/opendkim.service.generate && systemctl daemon-reload
    fi
  fi
}

etape_bal() {
  charger
  command -v doveadm >/dev/null || echec "Dovecot absent : étape « paquets » d'abord."
  local adresse empreinte
  for adresse in "${EMETTEUR}@${DOMAINE_B2}" "postmaster@${DOMAINE_B2}"; do
    dire "BAL ${adresse}"
    if grep -q "^${adresse}:" /etc/dovecot/bal_techniques.passwd 2>/dev/null; then
      echo "  existe déjà : mot de passe inchangé (pour le changer : doveadm pw, puis éditer le fichier)."
      continue
    fi
    echo "  Choisissez son mot de passe (il ne s'affiche pas, il n'est écrit nulle part en clair)."
    empreinte="$(doveadm pw -s SHA512-CRYPT)"
    printf '%s:%s\n' "$adresse" "$empreinte" >> /etc/dovecot/bal_techniques.passwd
    install -d -o vmail -g vmail -m 0700 "/var/vmail/${DOMAINE_B2}/${adresse%@*}"
    echo "  créée."
  done
  echo
  echo "  Pour TSF (secrets Supabase, JAMAIS dans le dépôt) : SMTP_USERNAME et POP3_USERNAME = ${EMETTEUR}@${DOMAINE_B2},"
  echo "  SMTP_PASSWORD et POP3_PASSWORD = le mot de passe choisi pour cette BAL."
}

etape_dkim() {
  charger
  if [[ "$SIGNATURE_DKIM" == "non" ]]; then
    dire "DKIM"; echo "  SIGNATURE_DKIM=non : pas de clé, la zone de ${DOMAINE_B2} n'est pas à HK INVEST."; return
  fi
  local dossier="/etc/opendkim/keys/${DOMAINE_B2}"
  dire "Clé DKIM ${SELECTEUR_DKIM}._domainkey.${DOMAINE_B2}"
  if [[ -f "${dossier}/${SELECTEUR_DKIM}.private" ]]; then
    echo "  la clé existe déjà : conservée."
  else
    # Possible avant « configurer » : la clé se publie dans le DNS avec le reste.
    install -d -o opendkim -g opendkim -m 0750 /etc/opendkim "${dossier}"
    opendkim-genkey -b 2048 -h sha256 -d "${DOMAINE_B2}" -s "${SELECTEUR_DKIM}" -D "${dossier}"
    chown opendkim:opendkim "${dossier}/${SELECTEUR_DKIM}.private" "${dossier}/${SELECTEUR_DKIM}.txt"
    chmod 0600 "${dossier}/${SELECTEUR_DKIM}.private"
  fi
  echo "  Enregistrement à publier (zone du domaine) :"
  cat "${dossier}/${SELECTEUR_DKIM}.txt"
}

etape_pare_feu() {
  charger
  dire "Pare-feu"
  echo "  SSH ne sera accepté que depuis ${ADMIN_SSH_CIDR}. Si ce n'est pas votre adresse, arrêtez-vous (Ctrl-C)."
  read -r -p "  Continuer ? [oui/non] " reponse
  [[ "$reponse" == "oui" ]] || echec "annulé."
  poser "${ICI}/nftables/nftables.conf.modele" /etc/nftables.conf 0755
  nft -c -f /etc/nftables.conf || echec "règles refusées par nft : rien n'est appliqué."
  echo "  règles valides"
  systemctl enable --now nftables
  nft -f /etc/nftables.conf
}

etape_demarrer() {
  charger
  dire "Services"
  local services=(dovecot postfix fail2ban)
  if [[ "$SIGNATURE_DKIM" == "oui" ]]; then services=(opendkim "${services[@]}"); fi
  systemctl enable "${services[@]}" chrony unattended-upgrades
  systemctl restart "${services[@]}"
  systemctl --no-pager --lines=0 status "${services[@]}" | grep -E '●|Active:'
}

case "${1:-}" in
  verifier)   etape_verifier ;;
  paquets)    etape_paquets ;;
  certificat) etape_certificat ;;
  configurer) etape_configurer ;;
  bal)        etape_bal ;;
  dkim)       etape_dkim ;;
  pare-feu)   etape_pare_feu ;;
  demarrer)   etape_demarrer ;;
  *) sed -n '2,24p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
