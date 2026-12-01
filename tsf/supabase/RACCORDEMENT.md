# Raccordement externe

Le backend est **gelé** sur les parties conformes. Toute évolution de la chaîne
B2, transport ou chiffrement doit désormais être motivée par un document
officiel, un retour du GIE, un retour du CNDA, ou un test réel qui échoue.

Ce fichier ne décrit que le raccordement : quoi renseigner, où, comment le
vérifier, et quelle preuve garder.

---

## Avant tout

**Le certificat se renseigne à UN seul endroit.** La table `gie_certificates`
fait autorité, et `app.certificat_chiffrement_actif()` est le seul chemin pour y
accéder — le transport et l'écran d'état appellent la même fonction. Les
variables `CHIFFREMENT_CERTIFICAT_DESTINATAIRE`, `CHIFFREMENT_AUTORITES` et
`CHIFFREMENT_LISTE_REVOCATION` ont disparu ; un test structurel vérifie
qu'aucun code ne les relira.

**Rien ne se met en dur.** Aucune valeur reçue du GIE ne doit entrer dans un
fichier source. Les variables `CHIFFREMENT_*`, `SMTP_*` et `POP3_*` vivent dans
l'environnement de la fonction Edge ; les valeurs de référentiel vivent en base.

---

## Checklist GIE

La campagne **VALID-PTV-001 v1.06** (Autres PS) fait référence. Son déroulé,
test par test, est dans [CAMPAGNE_GIE_VALID_PTV_106.md](CAMPAGNE_GIE_VALID_PTV_106.md) ;
les lignes ci-dessous sont dans l'ordre où la campagne les consomme. Toutes se
posent sur la **société de campagne dédiée**, jamais sur la société CNDA.

| # | Donnée reçue | À renseigner | Test | Résultat attendu | Preuve à conserver |
|---|---|---|---|---|---|
| G3 | Certificats d'autorité — AC Racine et AC FACTURATION-TEST (§ 5.3) | `POST /campagne/autorite`, une fois par autorité | `run_tests.sh` (suites 37, 40) puis `run_transport_tests.sh` | Empreinte rendue identique à celle publiée par le GIE ; `autorites_installees` passe à prêt | Les deux certificats et leurs empreintes SHA-256 |
| G2 | Certificat de chiffrement de chaque BAL — `01996`, `02997` | `POST /campagne/annuaire` (§ 5.5) : téléchargé, vérifié, importé par `import_gie_certificate` | idem, puis preuve croisée `ldapsearch` | `conforme: true` ; l'état affiche l'empreinte retenue | L'empreinte, recoupée par `ldapsearch`, et la ligne de trace |
| G4 | Liste de révocation (§ 5.6) | `POST /campagne/annuaire` (test `ANNUAIRE_LCR`) : signature vérifiée, importée par `import_gie_revocation_list` | idem | Liste installée ; « non révoqué » établi pour les certificats de G2 | La liste, sa date d'émission, sa prochaine mise à jour |
| G1 | Identifiant du logiciel de chiffrement — **reçu : `TESTTSF`** (service Validation, 14/09/2026), remplacé par le numéro de production seulement après réussite | `gie_campaign_parameters`, posé sur la société de campagne par `gie_campaign_configure_company()` | Test 3 de la campagne (§ 6.5) | `identifiant_chiffrement` vert ; `X-SV_CHIFFREMENT: TESTTSF` dans les en-têtes de l'aperçu | La réponse écrite du GIE, et le constat de Validation |
| G6 | Transport auto-hébergé HK INVEST, sans OCT : relais Postfix, BAL technique, retours POP3 | `SMTP_*` (relais HK INVEST, 465 TLS depuis Supabase Edge, où 25 et 587 sont interdits), `POP3_*` (995 TLS), `TELETRANSMISSION_ENV=GIE_VALIDATION`, `TELETRANSMISSION_TRANSPORT=smtp_cnda`, `CHIFFREMENT_CONTENU=cms`, `CHIFFREMENT_SUJET_ATTENDU` | `infra/transport-hk-invest/scripts/tests_connectivite.sh` (dns, serveur, rsv, entrant, authentification), puis `GET /campagne/sonde-transport`, puis `/campagne/apercu` | Plus aucun contrôle de transport en échec ; jeton d'aperçu délivré | L'aperçu, puis la ligne de trace de chaque envoi |
| G5 | Certificats **révoqués** fournis avec le plan (§ 6.9.1.2, § 6.9.1.4) | `POST /campagne/certificat-revoque`, pour `AUTRES_PS_2` et `AUTRES_PS_4` — rangés à part, jamais dans `gie_certificates` | Tests 5 et 7 de la campagne | Message de service **4000** reconnu et rattaché ; renvoi de la même facture, avec le certificat de G2, accepté | Le 4000 brut, la trace « attendu par le test », le constat de Validation sur le renvoi |
| G7 | Réponse sur la zone `norme` [00062] du type 000 | `b2_field_constants ('000','norme')`, et passer `confirmed` à vrai | `run_tests.sh` (suite 29) | La valeur assertée est celle que le GIE indique | La réponse écrite du Centre de Service |

**Rotation.** Un certificat de remplacement se charge par la même fonction :
elle insère une ligne neuve, l'ancienne demeure avec sa date. Une révocation
apprise par un message de service 4000 **hors campagne** se consigne par
`revoquer_certificat_hors_liste()`, qui ne modifie pas le certificat. En
campagne, le 4000 des tests 5 et 7 vise le certificat imposé, qui n'est pas au
magasin : rien à révoquer, seulement à renvoyer.

La question G7 est rédigée et prête à envoyer : voir
[QUESTION_GIE_ZONE_NORME.md](QUESTION_GIE_ZONE_NORME.md).

---

## Checklist CNDA

| # | Donnée reçue | À renseigner | Test | Résultat attendu | Preuve à conserver |
|---|---|---|---|---|---|
| C1 | RSP de campagne — paiement ou rejet | Rien à saisir : `import_return_file()` classe et rattache | `run_tests.sh` (suite 35), puis le retour réel | Le lot passe à `paye` ou à `rejet_ou_signalement` ; le rattachement se fait par `In-Reply-To` | Le RSP brut — il est conservé, et indestructible |
| C2 | Confirmation ou infirmation de la référence **531** comme paiement | `noemie_payment_references` : activer la référence confirmée, désactiver l'autre | `run_tests.sh` (suite 31) | La seule référence active est celle que le CNDA confirme | La réponse écrite ; les deux références restent en table avec leur source |
| C3 | Norme **NOEMIE-PS** — positions des zones | `noemie_field_layout`, puis `return_parsers.implemented` | Une suite dédiée, à écrire à ce moment-là | Les retours **déjà reçus** s'analysent rétroactivement, leur brut ayant été conservé | Le document NOEMIE-PS, avec sa version et sa date |
| C4 | Numéro de certificat CNDA, après certification | `companies.b2_cnda_certificate_number` | `run_tests.sh` (suite 33) | Hors mode test, le type 6 porte ce numéro et non la raison sociale | Le certificat délivré par le CNDA |
| C5 | Feu vert de passage en production | `companies.b2_test_mode = false` | `run_tests.sh` (suites 29 et 33) + contrôle avant envoi | `TESTCNDA0100` est refusé ; la description de contenu passe de `IRISTEST/B2` à `IRIS/B2` | Le procès-verbal de bascule et le premier flux réel accepté |

---

## Checklist SEFi

La voie SEFi est **éteinte** (`sefi_settings.enabled` faux, et l'absence de ligne
vaut désactivé). Rien de ce qui suit n'est requis pour l'homologation B2 : cette
section existe pour que le jour où le GIE répond, on sache quoi renseigner.

| # | Donnée reçue | À renseigner | Test | Résultat attendu | Preuve à conserver |
|---|---|---|---|---|---|
| S1 | Réponse aux onze questions de [QUESTIONS_GIE_SEFI.md](QUESTIONS_GIE_SEFI.md) | Rien encore : quatre d'entre elles décident de l'architecture | — | Les blocages de `sefi_readiness()` se lèvent un à un | La réponse écrite, question par question |
| S2 | Numéro d'autorisation CNDA, type « 4 » | `sefi_settings.authorization_number` | `run_tests.sh` (suite 38) | `sefi_readiness()` passe `numero_autorisation` à prêt | Le courrier du CNDA. **Distinct du numéro d'agrément B2** |
| S3 | Voie d'accès à la carte CPx — question Q4 | Une implémentation de `FournisseurAssertion` ; le port existe, l'implémentation non | `run_sefi_tests.sh` | Le refus `assertion_indisponible` disparaît | La réponse du GIE sur la CryptoLib mobile ou la passerelle d'assertion |
| S4 | SFG SCOR — PG, TT-TA, DICO — question Q1 | Les constructeurs SCANORDO et SEH, aujourd'hui en refus `sfg_scor_absentes` | `run_sefi_tests.sh` | Les trois `never` deviennent des fonctions | Les trois documents, avec leur version |
| S5 | Package TLSi bénéficiaire | `sefi_operations` : `contract_present` à vrai pour WS_BS1 et WS_BS2 | `run_tests.sh` (suite 38) | Le registre cesse de les déclarer absents | Le package et sa date de récupération |
| S6 | Confirmation des adresses de téléservice | `sefi_endpoints.confirmed` | Premier appel réel abouti | L'adresse passe de « citée » à « éprouvée » | La trace de l'appel, journalisée dans `sefi_exchanges` |
| S7 | Réponse sur les plages de numéros de lot — question **Q2** | Rien tant que la réponse n'est pas écrite | — | **Si la réponse impose la contrainte au B2 seul, c'est le seul point de ce dossier qui rouvrirait la chaîne gelée** | La réponse écrite du Centre de Service |

**Activation.** Elle se fait par une seule écriture, et jamais par effet de bord :

```sql
insert into public.sefi_settings (company_id, enabled) values ('…', true);
```

Elle n'a aucun effet sur la voie B2 : `facturation_engine()` rend la ligne `b2`
sans lire un seul réglage SEFi, et la suite 38 le vérifie en comparant l'état
avant et après.

---

## Checklist PEC+

PEC+ est éteint (`pecplus_settings.enabled` faux, absence de ligne = désactivé).
C'est le seul des trois modules qui soit **réellement appelable** dès que le
compte et le numéro d'autorisation existent : il s'authentifie par identifiant et
mot de passe Espace pro, pas par carte.

| # | Donnée reçue | À renseigner | Test | Résultat attendu | Preuve à conserver |
|---|---|---|---|---|---|
| P1 | Compte Espace pro du transporteur | `pecplus_settings.espace_pro_login` — **jamais le mot de passe** | `run_tests.sh` (suite 39) | `pecplus_readiness()` passe `compte_espace_pro` à prêt | Le courrier postal portant le code provisoire, et la confirmation d'activation. Inscription sur https://espacepro.ameli.fr, code sous huit jours |
| P2 | Numéro d'autorisation CNDA, type « 4 » | `pecplus_settings.authorization_number` | `run_tests.sh` (suite 39) | `numero_autorisation` passe à prêt | Le courrier du CNDA. **Distinct** du numéro d'agrément B2 et de celui de SEFi — question Q9 |
| P3 | Nom, version et UUID d'instance déclarés au CNDA | `software_name`, `software_version`, `software_instance` | `run_tests.sh` (suite 39) | `pecplus_nom_fichier_traces()` rend le nom au gabarit `PECTPIACS_traces_…` | La déclaration au CNDA |
| P4 | Offre retenue — consultation seule, ou facturation | `pecplus_settings.offer` | `run_tests.sh` (suite 39) | L'offre déclarée correspond à l'autorisation demandée | FACT-SFG-037 § 2.3 : le LPS est autorisé pour l'une **ou** l'autre |
| P5 | Cadre d'interopérabilité CI-CNAMTS-DC v1.0.2 et son erratum — question **Q2** | Rien à saisir : il conditionne la liaison sécurisée | — | `cadre_interoperabilite` cesse d'être un blocage | Les deux documents, avec leur version |
| P6 | Réponse sur **DS_PEC_125** — question **Q1** | Le lecteur suit aujourd'hui l'exemple officiel, pas le texte | `run_pecplus_tests.sh` | Le destinataire de règlement est lu au bon endroit | La réponse écrite du Centre de Service |
| P7 | Premier appel réel abouti | `pecplus_endpoints.confirmed` | Appel réel puis suite 39 | L'adresse passe de « citée » à « éprouvée » | La trace de l'appel, journalisée dans `pecplus_requests` |
| P8 | Feu vert de présérie | `traces_enabled` à vrai, puis export | `pecplus_traces()` sur trois mois | Le CSV porte 29 colonnes, en-têtes normatifs | Le fichier envoyé, et l'accusé du GIE |

**Activation.** Une seule écriture, sans effet de bord sur les autres voies :

```sql
insert into public.pecplus_settings (company_id, enabled) values ('…', true);
```

**Le mot de passe ne se renseigne nulle part.** Il n'existe aucune colonne pour
l'accueillir, et la suite 39 refuse qu'il en apparaisse une. Il est saisi par le
transporteur au démarrage de sa session et vit en mémoire, le temps de celle-ci.

Les neuf questions ouvertes sont dans
[QUESTIONS_GIE_PECPLUS.md](QUESTIONS_GIE_PECPLUS.md).

---

## Après chaque raccordement

```bash
./supabase/scripts/run_tests.sh
```

Une seule commande : elle rejoue les 39 suites SQL sur une base neuve, puis les
51 tests de transport si `node` et `openssl` sont présents, puis les 97 tests de
SEFi et les 81 de PEC+ si `node` est présent. Les tests iOS se lancent séparément
par Xcode.

`TSF_PEC_EXEMPLES` active en plus la confrontation aux exemples officiels du GIE,
qui ne sont pas dans le dépôt.

Un raccordement n'est acquis que lorsque la suite passe. Un test qui échoue est
d'ailleurs l'un des quatre motifs qui autorisent à rouvrir le code gelé — les
trois autres étant un document officiel, un retour du GIE et un retour du CNDA.
