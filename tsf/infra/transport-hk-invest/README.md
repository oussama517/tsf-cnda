# Transport auto-hébergé HK INVEST — TSF, serveur Linux, messagerie propre

Architecture retenue pour la campagne VALID-PTV-001 v1.06, sans OCT ni
transporteur externe. **Rien de ce dossier n'a été installé ni exécuté** : ce
sont des modèles, un script d'installation par étapes et des tests non
destructifs, à dérouler sur le serveur de HK INVEST.

Le moteur B2 n'est pas concerné : TSF garde son chiffrement, son enveloppe et
sa relève ; seules les variables `SMTP_*` et `POP3_*` pointeront vers ce serveur.

## Architecture

```
 App iOS TSF ──(jeton utilisateur)──▶ Supabase : base + fonction « teletransmission »
                                         │                          ▲
                        SMTPS 465, AUTH  │                          │ POP3S 995 (relève)
                                         ▼                          │
                  ┌──────────── serveur Linux HK INVEST ────────────┴──┐
                  │ Postfix ──(LMTP)──▶ Dovecot : BAL technique (Maildir) │
                  │   │  OpenDKIM (signature)       ▲                  │
                  └───┼──────────────────────────────┼─────────────────┘
                      │ SMTP 25 (MX du RSV)          │ SMTP 25 (retours)
                      ▼                              │
              smtp60.rsv.rss.fr ── frontal VL ───────┘
              (31.44.208.128)      émet depuis 31.44.208.129-140

 Fonction ──LDAP 389──▶ annuaire.sesam-vitale.fr (certificats, liste de révocation)
```

- **Aller** : TSF chiffre (S/MIME), se connecte au port 465 de Postfix en TLS,
  s'authentifie, dépose le message vers `XXYYY@YYY.XX.rss.fr`. Postfix le signe
  (DKIM) et le remet au MX du RSV sur le port 25.
- **Retours** : le frontal renvoie messages de service, ARL/RSP et avis
  d'acheminement à l'adresse `From` du flux aller (ETS-DT-001 § 5.1.4), c'est-à-dire la
  BAL technique ; Postfix les livre à Dovecot ; TSF les relève en POP3S.
- **SHA-1** : l'IGC OSI de test signe en SHA-1 ; TSF ne l'admet que sous
  `TELETRANSMISSION_ENV=GIE_VALIDATION`, jamais ailleurs.

## Composants du serveur (Debian 12 ou Ubuntu 24.04, IPv4 fixe)

| Paquet | Rôle |
|---|---|
| `postfix` | MTA : 465 pour TSF, 25 pour les retours, remise au RSV |
| `dovecot-core`, `dovecot-pop3d`, `dovecot-lmtpd` | BAL technique en Maildir, POP3S, livraison LMTP, authentification SASL de Postfix |
| `opendkim`, `opendkim-tools` | signature DKIM des flux sortants |
| `certbot` | certificat TLS de `mail.b2.<domaine>` |
| `nftables` | pare-feu (entrée et sortie) |
| `fail2ban`, `python3-systemd` | bannissement des essais de mot de passe sur 465, 995, 22 (lit le journal systemd : sans `python3-systemd`, il ne démarre pas sur Debian 12) |
| `unattended-upgrades`, `chrony` | correctifs de sécurité, heure exacte |
| `ca-certificates`, `dns-root-data`, `gettext-base` | autorités TLS, ancre DNSSEC d'OpenDKIM, `envsubst` |
| `dnsutils`, `netcat-openbsd`, `openssl`, `swaks`, `libnet-ssleay-perl`, `ldap-utils` | tests (`swaks` ne parle TLS qu'avec `libnet-ssleay-perl`) |

## DNS (zone du domaine HK INVEST)

Voir `dns/zone-b2.modele`. Sous-domaine dédié `b2.<domaine>` :

| Nom | Type | Valeur |
|---|---|---|
| `mail.b2` | A | `<IPv4>` |
| `b2` | MX | `10 mail.b2.<domaine>.` |
| `b2` | TXT | `"v=spf1 ip4:<IPv4> -all"` |
| `mail.b2` | TXT | `"v=spf1 ip4:<IPv4> -all"` |
| `tsf1._domainkey.b2` | TXT | `"v=DKIM1; k=rsa; s=email; p=<clé publique>"` (imprimée par `installer.sh dkim`) |
| `_dmarc.b2` | TXT | `"v=DMARC1; p=none; adkim=s; aspf=s; rua=mailto:postmaster@b2.<domaine>"` |
| PTR (chez l'hébergeur) | PTR | `<IPv4>` → `mail.b2.<domaine>.` |

Le nom HELO, le PTR, l'A et le certificat coïncident. Un AAAA est permis :
Postfix et Dovecot écoutent aussi en IPv6, la remise au RSV part en IPv4.

### Sans domaine propre : le nom de l'instance

Scaleway nomme chaque instance `<id>.pub.instances.scw.cloud`, avec un A et un
AAAA vers ses adresses. Ce suffixe figure à la liste des suffixes publics : le
nom a droit à son certificat Let's Encrypt. En attendant un domaine HK INVEST :

- `DOMAINE_B2` = `HOTE_MX` = `<id>.pub.instances.scw.cloud`, `SIGNATURE_DKIM=non` ;
- BAL technique `992521013@<id>.pub.instances.scw.cloud` : sans MX, le courrier
  arrive par l'A (RFC 5321 § 5.1) ;
- aucun enregistrement à créer ; seul le PTR de l'IP est à poser sur ce nom
  (console : Flexible IPs → Edit reverse) ;
- limites : ni SPF, ni DKIM, ni DMARC (la zone est à Scaleway) ; le nom
  disparaît avec l'instance. Pour la production, un domaine HK INVEST.

## Hébergement Scaleway (constats du 15/09/2026)

- Les « Dedibox VPS » (VPS-START-…) bloquent le SMTP sans recours : inutilisables.
- Une Instance CPU (PAR1, Debian 12, IPv4 publique) convient : vérifier
  l'identité de l'organisation, puis cocher « Enable SMTP » dans son groupe de
  sécurité.
- L'IPv4 de l'instance est un bail DHCP de 6 h : le pare-feu laisse passer son
  renouvellement (UDP 67/68), sans quoi l'instance perd son adresse.

Relevé depuis une instance Scaleway, EHLO puis QUIT, sans `MAIL FROM` :
`smtp60.rsv.rss.fr:25` répond `220 smtp-docaposte.rss.fr ESMTP Postfix` et
annonce PIPELINING, SIZE 20971520, ETRN, ENHANCEDSTATUSCODES, 8BITMIME, DSN,
CHUNKING — **pas de STARTTLS** : la remise au RSV se fait en clair, le contenu
étant chiffré en S/MIME par TSF (`smtp_tls_security_level = may`). L'acceptation
au `RCPT TO` reste inconnue : seul un vrai envoi la montrera.

## Ports

| Sens | Port | Pour |
|---|---|---|
| Entrée | 25/tcp | retours du RSV (tracés s'ils viennent d'ailleurs que 31.44.208.0/24) |
| Entrée | 465/tcp | dépôt par TSF (TLS implicite, authentifié) |
| Entrée | 995/tcp | relève par TSF (POP3S) |
| Entrée | 80/tcp | renouvellement Let's Encrypt |
| Entrée | 22/tcp | administration, depuis `ADMIN_SSH_CIDR` seulement |
| Sortie | 25/tcp | **vers 31.44.208.128 seulement** (MX du RSV) — l'hébergeur doit le débloquer |
| Sortie | 53, 123 | DNS, NTP |
| Sortie | 80, 443 | mises à jour, Let's Encrypt |
| Sortie | 389/tcp | annuaire OSI (preuve croisée `ldapsearch`) |

Fermés : 587, 110, 143, 993 ; aucun IMAP, aucun POP3 en clair. Supabase Edge
interdit les ports sortants 25 et 587 : TSF dépose donc sur **465**.

## La BAL technique

| Élément | Valeur |
|---|---|
| Adresse | `992521013@b2.<domaine>` — partie locale = numéro émetteur confirmé |
| Rôle | expéditrice des flux (`From` et enveloppe) et destinataire des retours |
| Identifiant SASL et POP3 | la même adresse ; mot de passe choisi à l'installation, empreinte SHA512-CRYPT |
| Stockage | `/var/vmail/b2.<domaine>/992521013/Maildir/` (propriétaire `vmail`, uid 5000) |
| Envoi autorisé | en son nom seul (`reject_sender_login_mismatch`), vers `*.rss.fr` seulement |
| Réception | tout message adressé à elle ; toute autre adresse du domaine est refusée |
| Conservation | aucune suppression par TSF (`POP3_SUPPRIMER_APRES_RELEVE=non`) : la boîte garde les preuves |
| Boîte annexe | `postmaster@b2.<domaine>` (RFC 5321, rapports DMARC) ; `abuse@` y renvoie |

## Récupération des retours

1. Le frontal envoie à `992521013@b2.<domaine>` ; le MX `mail.b2.<domaine>` reçoit
   sur le port 25 et Postfix livre à Dovecot par LMTP.
2. TSF relève par `POST /teletransmission/poll` : POP3S 995, UIDL, **sans suppression**.
3. Chaque message est importé brut avec ses en-têtes (`Subject`, `In-Reply-To`,
   `Content-Description`) : 4000 et autres messages de service par RG_PR600-602,
   RSP 531/900, avis de remise et de non-remise ; rattachement au lot par `In-Reply-To`.
4. La trace de campagne (`GET /campagne/trace`) montre le code et le statut final.

La relève se déclenche avec le jeton d'un utilisateur de la société de
campagne ; une relève automatique sans utilisateur n'est pas encore raccordée.

## Variables de la fonction (secrets Supabase, jamais dans le dépôt)

```
TELETRANSMISSION_ENV=GIE_VALIDATION
TELETRANSMISSION_TRANSPORT=smtp_cnda
SMTP_HOST=mail.b2.<domaine>      SMTP_PORT=465   SMTP_CHIFFREMENT=tls
SMTP_USERNAME=992521013@b2.<domaine>   SMTP_EXPEDITEUR=992521013@b2.<domaine>   SMTP_PASSWORD=<secret>
POP3_HOST=mail.b2.<domaine>      POP3_PORT=995   POP3_CHIFFREMENT=tls
POP3_USERNAME=992521013@b2.<domaine>   POP3_PASSWORD=<secret>   POP3_SUPPRIMER_APRES_RELEVE=non
CHIFFREMENT_CONTENU=cms   CHIFFREMENT_COMPRESSION=non
CHIFFREMENT_SUJET_ATTENDU={"C":"FR","O":"GIE-SESAM-VITALE-TEST","OU":"AC-FACTURATION-TEST"}
```

## Installation (sur le serveur)

```bash
cp variables.env.exemple variables.env    # puis compléter
sudo ./scripts/installer.sh verifier
sudo ./scripts/installer.sh paquets
sudo ./scripts/installer.sh certificat    # imprime la commande certbot, à lancer vous-même
sudo ./scripts/installer.sh configurer
sudo ./scripts/installer.sh bal
sudo ./scripts/installer.sh dkim          # imprime l'enregistrement DKIM à publier
sudo ./scripts/installer.sh pare-feu
sudo ./scripts/installer.sh demarrer
```

## Tests non destructifs

Aucun ne dépose ni ne retire de message : pas de `MAIL FROM`, `RCPT`, `DATA`,
`RETR`, `DELE`.

```bash
./scripts/tests_connectivite.sh dns                # n'importe où
sudo ./scripts/tests_connectivite.sh serveur       # sur le serveur
./scripts/tests_connectivite.sh rsv                # sur le serveur : EHLO/STARTTLS au MX du RSV, puis QUIT
./scripts/tests_connectivite.sh entrant            # depuis l'extérieur
./scripts/tests_connectivite.sh authentification   # depuis l'extérieur : AUTH puis QUIT
```

Puis côté TSF, une fois les secrets posés : `GET /teletransmission/campagne/sonde-transport`
— connexion et authentification SMTP (sans `MAIL FROM`) et POP3 (jusqu'à `STAT`),
depuis là où la fonction tourne réellement.
