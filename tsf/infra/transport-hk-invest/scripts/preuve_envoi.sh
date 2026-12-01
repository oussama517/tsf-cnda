#!/usr/bin/env bash
# =============================================================================
# Preuve de remise d'un envoi TSF — à lancer SUR le serveur, en lecture seule.
#
#   ssh <compte>@mail.b2.<domaine> 'sudo bash -s' < infra/transport-hk-invest/scripts/preuve_envoi.sh
#   ssh <compte>@mail.b2.<domaine> 'sudo bash -s -- "2026-09-18 07:30:00"' < …/preuve_envoi.sh
#
# Le premier argument est le début de la fenêtre, EN UTC (par défaut : l'envoi
# CNDA du 18/09/2026). La fenêtre court jusqu'à maintenant.
#
# Ce que fait le script, et rien d'autre :
#   1. l'horloge du serveur — les fichiers de rsyslog sont en heure LOCALE ;
#   2. les dépôts faits par la BAL technique (sasl_username=992521013@…) et les
#      messages dont le Message-ID est un compostage TSF ;
#   3. pour chacun, TOUTES les lignes de son identifiant de file : dépôt,
#      Message-ID, expéditeur, remise (to=, relay=, status=) ;
#   4. la file d'attente, au cas où le message y serait encore (différé).
#
# Aucune écriture, aucun redémarrage, aucune suppression.
# =============================================================================
set -uo pipefail

DEBUT="${1:-2026-09-18 07:30:00}"

echo "== Horloge du serveur"
date -u '+   maintenant : %Y-%m-%d %H:%M:%S UTC'
timedatectl 2>/dev/null | sed -n 's/^ *Time zone: /   fuseau      : /p'

# Les lignes Postfix de la fenêtre : le journal systemd d'abord (heures UTC),
# puis les fichiers de rsyslog s'il y en a (heures locales, non filtrées ici).
lignes_postfix() {
  if command -v journalctl >/dev/null 2>&1; then
    journalctl --utc -o short-iso --no-pager --since "${DEBUT} UTC" 2>/dev/null | grep 'postfix/'
  fi
  if ls /var/log/mail.log* >/dev/null 2>&1; then
    zgrep -h 'postfix/' /var/log/mail.log* 2>/dev/null | sed 's/^/[rsyslog, heure locale] /'
  fi
}

TOUT="$(lignes_postfix)"
echo "== ${DEBUT} UTC → maintenant : $(printf '%s\n' "$TOUT" | grep -c 'postfix/') ligne(s) Postfix"

# Identifiants de file : dépôts de la BAL technique, et Message-ID au format
# d'un compostage TSF (19 chiffres @ le domaine de la BAL).
FILES="$(printf '%s\n' "$TOUT" \
  | grep -E 'sasl_username=992521013@|message-id=<[0-9]{19}@' \
  | grep -oE 'postfix/[a-z/]+\[[0-9]+\]: [0-9A-Za-z]{6,}:' \
  | awk '{print $2}' | tr -d ':' | sort -u)"

if [[ -z "$FILES" ]]; then
  echo "   aucun dépôt de la BAL technique dans la fenêtre"
else
  for id in $FILES; do
    echo
    echo "== File ${id}"
    printf '%s\n' "$TOUT" | grep -F " ${id}: " | sed 's/^/   /'
  done
fi

echo
echo "== File d'attente (messages encore à remettre)"
postqueue -p 2>/dev/null | sed 's/^/   /' || echo "   postqueue indisponible"
