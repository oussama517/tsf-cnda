# TeletransmissionService — télétransmission directe CNDA, sans OCT

Couche de transport des flux B2 vers l'environnement de tests du CNDA, et de
relève des retours. Elle ne dépend pas du moteur de facturation, et le moteur ne
dépend pas d'elle.

## Ce qui est prêt, et ce qui attend

| Élément | État |
|---|---|
| Interface `TransportProvider` | ✅ écrite |
| `ExportManuelTransport` | ✅ opérationnel — c'est ainsi que les flux partent aujourd'hui |
| `MockCndaTransport` | ✅ **cycle complet éprouvé sans le GIE** — suite de tests 27 |
| Idempotence et anti-doublon des envois | ✅ en base, éprouvés |
| Reprise sur échec (`transmission_retry_advice`) | ✅ liste fermée d'erreurs rejouables |
| Familles de retours et registre de parseurs | ✅ déclarées ; parseurs ⛔ **bloqués** sur ETS-DT-003 |
| Routage TOD | ⚠️ service et invariant prêts, **table vide** — la TOD vient du GIE |
| `DirectCndaSmtpTransport` (client SMTP) | ⚠️ **écrit, jamais exécuté** — paramètres CNDA manquants |
| `Pop3Mailbox` (client POP3) | ⚠️ **écrit, jamais exécuté** — coordonnées de BAL manquantes |
| Stockage brut, classification, rattachement, idempotence, statuts | ✅ en base, éprouvés par les tests 20 à 24 |
| Analyse détaillée des retours NOEMIE | ⛔ **bloquée** — documentation ETS-DT-003 absente |

**Rien de ce répertoire n'a été exécuté.** Deno n'est pas installé sur la
machine de développement, et aucun serveur de test n'a été monté : le code n'a
été ni lancé, ni vérifié par le compilateur TypeScript. Ce qui est éprouvé l'est
en base, où les tests tournent.

## Où vit quoi, et pourquoi

Tout ce qui **se raisonne** vit en SQL : classification d'un retour,
rattachement au lot et à la facture, idempotence, dérivation des statuts,
contrôle du fichier avant envoi. C'est du code éprouvable aujourd'hui, sans
réseau et sans les paramètres du CNDA — et il l'est, par les suites 20 à 24.

Tout ce qui **parle au réseau** vit ici : clients SMTP et POP3, configuration.
C'est précisément ce qu'on ne peut pas éprouver avant d'avoir les paramètres.

Cette frontière n'est pas de commodité. Elle maximise la surface vérifiée : le
jour où les paramètres arrivent, ce qui reste à valider est un tuyau, pas une
logique.

| Fichier | Rôle |
|---|---|
| `config.ts` | Lecture stricte de l'environnement. Aucune valeur par défaut, échec bruyant. |
| `transport.ts` | `TransportProvider` : `sendB2()` et `pollReturns()`. |
| `smtp.ts` | `DirectCndaSmtpTransport` et `ExportManuelTransport`. |
| `pop3.ts` | `Pop3Mailbox` : relève par UIDL, sans classer ni supprimer sans ordre. |
| `entetes.ts` | Extrait d'un retour `Subject`, `In-Reply-To`, `Content-Description`… (annexe A3-2, single part et multipart) : c'est par eux que la base reconnaît un message de service 4000 (RG_PR600 à 602). |
| `flux.ts` | Lecture ligne à ligne, partagée par les deux protocoles. |
| `returns.ts` | `ReturnParser`, les trois familles — `ServiceMessage`, `PaymentReturn531`, `RejectionReturn900` — et leur registre. Aucune n'est écrite : chacune dit ce qui lui manque. |
| `ldap.ts` | Client LDAPv3 minimal — bind anonyme, recherche `baseObject`, un attribut — pour l'annuaire de l'IGC OSI. Réseau injecté. |
| `annuaire.ts` | Tests 5.5 et 5.6 de VALID-PTV-001 v1.06 : télécharge, vérifie (six contrôles, signature de la liste), importe par les fonctions existantes, consigne. |
| `campagne.ts` | Envois de campagne : aperçu qui n'envoie rien et rend un jeton, envoi sur ce jeton, compression par test, certificat révoqué imposé pour 6.9.1.2 et 6.9.1.4. |
| `envoi.ts` | La remise d'un lot : `check_transmission_recordable()` AVANT la remise — rien ne part qui ne pourrait être consigné —, et un reçu rendu en entier même si la consignation échoue. |
| `releve.ts` | Relève bornée par `depuis` (la BAL est partagée entre la campagne GIE et la recette CNDA), aperçu sans import, sujets de l'aller cités par les retours. |
| `db.ts` | Appels aux RPC et lectures sous RLS. Aucun SQL n'est écrit ici. |
| `index.ts` | `POST /send`, `POST /poll` (`{ depuis?, apercu? }`), `POST /reconcilier`, `POST /repackage`, `GET /retry`, `GET /config`, et les routes `/campagne/*` — voir [CAMPAGNE_GIE_VALID_PTV_106.md](../../CAMPAGNE_GIE_VALID_PTV_106.md). |

## Le cycle

```
build_b2_file()  →  b2_file_preflight()  →  check_transmission_recordable()
                                                     ↓
                                       TransportProvider.sendB2()
                                                     ↓
                                       record_transmission_attempt()
                                                     ↓
                          Frontal CNDA  →  BAL retour  →  pollReturns()
                                                     ↓
                                          import_return_file()
                                    (brut conservé, classé, rattaché)
                                                     ↓
                                app.batch_teletransmission_status()
```

Un envoi accepté par le relais mais resté sans trace — l'incident du
18/09/2026 — se consigne après coup par `POST /reconcilier { batchId, depuis }` :
le sujet de l'aller est LU dans les retours reçus depuis la borne, vérifié par
`reconcile_transmission_attempt()` (mode test seulement), et l'envoi est daté de
son compostage. Les retours s'importent ENSUITE : figés à l'import, ils ne se
rattachent à leur lot que si l'envoi y est déjà consigné.

Un lot rejeté ne se renvoie pas à l'identique : `POST /repackage` appelle
`repackage_batch()`, qui clôt le lot fautif et reprend ses factures dans un lot
au **rang neuf** — le Frontal refuse un rang déjà reçu pendant ses 160 jours de
rétention.

Le contrôle avant envoi passe **deux fois** : ici, pour ne pas déranger le
Frontal avec un fichier qu'il rejettera ; et dans
`record_transmission_attempt()`, qui refuse d'enregistrer une transmission
acceptée sur un fichier fautif. La seconde est celle qui compte — elle tient
même si l'envoi vient d'ailleurs.

## Le cycle simulé, aujourd'hui

`TELETRANSMISSION_TRANSPORT=mock` fait tourner la chaîne entière sans réseau :

```
B2 → envoi simulé → journal → retour simulé → classement → rattachement → statut
```

Huit scénarios, tous éprouvés par la suite 27 : envoi réussi, erreur de
transport, nouvelle tentative après échec, message de service, paiement 531,
rejet 900, retour inconnu, retour illisible, doublon de retour.

Les scénarios vivent **en base** — `mock_cnda_send()` et `mock_cnda_return()` —
et non ici. Deux implémentations d'un même simulateur finiraient par diverger,
et c'est celle qu'on ne teste pas qui mentirait. Le transport TypeScript se
contente de les appeler.

Un envoi simulé est journalisé avec le transport `mock`, valeur à part entière
et non drapeau : le dossier de conformité ne doit pas pouvoir présenter une
transmission simulée comme réelle.

## Statuts

Aucun n'est stocké. Tous se déduisent des faits, qui sont immuables : une
tentative d'envoi, un fichier retour.

`prepare` · `fichier_produit` · `erreur_transport` · `attente_rsp` ·
`message_de_service` · `paye` · `rejet_ou_signalement` · `retour_a_classer`

`rejet_ou_signalement` couvre la référence NOEMIE 900. Le volet technique range
sous cette même référence « les rejets ou signalements éventuels de certaines
prestations » ; les séparer suppose de lire le contenu du RSP, donc ETS-DT-003.
Deux statuts dont l'un serait attribué au hasard vaudraient moins qu'un seul,
honnête.

## Avant de brancher l'environnement réel

Douze paramètres manquent, listés au § 20 de la spécification. Les plus
urgents :

- serveur SMTP, port, mécanisme d'authentification, chiffrement attendu ;
- identifiant de la boîte émettrice ;
- serveur, protocole, port et identifiants de la boîte de retour ;
- **règles exactes d'encapsulation et de nommage des fichiers** — une seule
  forme est implémentée, et elle ne s'active que si `SMTP_ENCAPSULATION` la
  nomme explicitement ;
- documentation **ETS-DT-003**, sans laquelle aucun champ NOEMIE n'est lu.

Aucune de ces valeurs n'est devinée. Copier `.env.example` vers un gestionnaire
de secrets, jamais vers un fichier versionné.

## Déploiement local

`supabase/config.toml` porte `[edge_runtime] enabled = false`. Le passer à
`true` demande Docker et n'a pas été fait : rien dans ce répertoire ne peut être
exercé utilement tant que les paramètres manquent.

```bash
supabase functions deploy teletransmission
supabase secrets set --env-file supabase/functions/teletransmission/.env
```

## Éprouver le chiffrement, hors ligne

```bash
./supabase/scripts/run_transport_tests.sh
```

Le script fabrique une infrastructure de clés de laboratoire — autorité racine,
autorité intermédiaire, un destinataire valide, un révoqué, un périmé, un sans
Key Usage, et la liste de révocation qui va avec — puis lance les tests et jette
le tout. Rien n'est écrit dans le dépôt, aucune clé privée n'en approche.

Il faut `node` et `openssl`. Ni compte, ni réseau, ni accès au GIE.

### Ce que ces tests établissent

Que notre objet CMS est bien formé, et la preuve n'est pas une assertion sur nos
propres octets : **c'est OpenSSL qui le déchiffre**. Une implémentation qui se
relit elle-même ne prouve rien.

Que les six vérifications d'ETS-DT-001 § 6.2.4 refusent ce qu'elles doivent
refuser — certificat révoqué, périmé, sans Key Usage, au mauvais sujet, à la
mauvaise adresse, signé par une autorité inconnue, ou dont la signature a été
altérée d'un seul octet.

Que la compression a lieu **avant** le chiffrement, que le troisième sous-champ
`/Z` suit la compression réellement appliquée, et que le plafond de 7 Mo refuse
au lieu de tronquer.

Que l'enveloppe SMTP est celle de l'annexe A3-1, et qu'elle ne laisse
transparaître ni le nom du fichier, ni son contenu.

### Ce qu'ils n'établissent pas

Que le Frontal l'acceptera. Cette preuve-là ne s'obtient qu'en campagne
officielle, et aucun test local ne peut en tenir lieu.

### Le raccordement, le jour venu

Rien de ce qui est testé ici ne changera. Le GIE remet un certificat, une liste
de révocation, les certificats d'autorité et un identifiant de chiffrement ; ils
entrent par `CHIFFREMENT_*` et par `companies.gie_encryption_software_id`. Le
code n'a pas à bouger — c'est tout l'objet d'avoir tenu les certificats, les
adresses et les valeurs attendues hors du module.
