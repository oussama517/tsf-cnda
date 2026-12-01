# Campagne GIE VALID-PTV-001 v1.06 — Autres PS / taxi conventionné

Mode opératoire. Il dit, test par test, ce qui doit être réuni, comment le
vérifier **sans rien envoyer**, comment exécuter, ce qu'on attend, et quelle
preuve garder.

- **Référence** : VALID-PTV-001 v1.06 (§ 3.1, chapitre 5, § 6.2, § 6.4, § 6.5,
  § 6.9), transmis par l'interlocuteur Validation. ETS-DT-001 v01.52.00 pour la
  forme des messages (annexes A3-1 et A3-2, RG_PR600 à 606).
- **Règle** : aucun envoi réel sans aperçu préalable. `/campagne/apercu`
  n'envoie rien et rend un jeton ; `/campagne/envoi` n'envoie que sur ce jeton.
- **Critère de réussite des Autres PS** : l'acceptation du flux par le frontal
  (§ 6.2). Il n'y a **pas d'ARL**, et son absence n'est pas une erreur. C'est
  l'interlocuteur Validation qui constate l'acceptation ; son constat se
  consigne par `/campagne/confirmer`.

---

## 0. Réponse officielle du service Validation (14/09/2026)

| Valeur | Confirmée | Où elle vit |
|---|---|---|
| `X-SV_CHIFFREMENT` | `TESTTSF` — remplacé par le numéro de production **seulement après** réussite de la campagne | `gie_campaign_parameters`, posé par `gie_campaign_configure_company()` |
| Numéro émetteur | `992521013`, conservé pour le premier test ; son ajout au frontal est demandé en parallèle | idem, seule valeur acceptée |
| Type émetteur | `TP` | idem |
| Type destinataire | `CT` | idem |
| Destination du premier test | `01996@996.01.rss.fr` | idem |

Migration `20260914140000_gie_campagne_reponse_validation.sql` ; la société CNDA
n'en reçoit rien.

### Seconde réponse, 15/09/2026

| Question | Réponse du service Validation |
|---|---|
| Déclarer l'IP du relais HK INVEST ? | Non, pas besoin de la déclarer au préalable |
| Retours | Le frontal de tests ne renvoie **pas de RSP** ; certains messages de service ne sont pas renvoyés pour les flux IRIS/B2 « Autres PS » ; **le 4000 est bien renvoyé** |
| Ajout de `992521013` au frontal | A priori inutile : catégorie IRIS/B2, hors flux EPS/CP. Le détail du contrôle `identite_emetteur`, qui le dit « demandé en parallèle », est dépassé |
| Certificats révoqués | Joints : `Cert_Revoque_02997` — voir Q2 et Q7 (§ 6) |
| Profil | `IRISTEST/B2` confirmé |

## 0 bis. Relevé réel de l'annuaire, 14/09/2026

Lecture seule de l'annuaire, bind anonyme, depuis le poste de développement.
Rien n'a été importé dans une base réelle, rien n'a été envoyé.

| Élément | Constat |
|---|---|
| Annuaire `ldap://annuaire.sesam-vitale.fr:389` | Joignable depuis Internet (194.206.122.25). Le client LDAP de TSF et `ldapsearch` rendent les mêmes octets |
| Certificat `01996@996.01.rss.fr` | Série `67CC3C994881F5EDDA33F19D9FC4CD2CCE0229E8`, SHA-256 `4A:4A:DD:7E:9A:95:E8:C8:F2:8E:55:99:E9:08:FC:93:C9:AE:29:0E:D4:94:7F:3A:AE:36:12:4E:7C:AC:EF:9D`, valide du 13/02/2026 au 14/02/2032 |
| Certificat `02997@997.02.rss.fr` | Série `61837A5BADEF8957EFB95B54362966B289E6DFD0`, SHA-256 `6F:77:8D:C5:4E:A1:23:DC:92:83:7C:57:F6:D9:8E:90:C5:2B:E0:6F:B9:8E:67:5F:86:A6:4F:AB:14:96:EB:8E`, valide du 19/02/2025 au 20/02/2031 |
| Sujet réel des certificats de BAL | `C=FR, O=GIE-SESAM-VITALE-TEST, OU=AC-FACTURATION-TEST, CN=<BAL>` — aucune des trois écritures des documents. D'où `CHIFFREMENT_SUJET_ATTENDU={"C":"FR","O":"GIE-SESAM-VITALE-TEST","OU":"AC-FACTURATION-TEST"}` |
| AC FACTURATION-TEST | Publiée (`cACertificate;binary`) sur `cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr` ; SHA-256 `FF:3E:84:8B:47:8A:5E:D5:29:2C:D5:78:C5:2A:51:14:01:96:62:23:FA:B3:17:DE:96:72:A8:1C:72:BA:5F:2E` |
| AC racine de test | Publiée sur `cn=AC-SESAM-VITALE-TEST-2034,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr` ; auto-signée, jusqu'au 18/04/2034 ; SHA-256 `B9:02:C3:2A:FD:53:1C:F6:53:87:37:01:CE:89:63:72:EC:FA:7D:39:B9:31:21:82:6D:0B:7C:3D:84:CD:0B:0E` |
| Liste de révocation | Émise le 13/09/2026, prochaine le **13/10/2026** (à retélécharger si l'envoi est plus tardif), 25 numéros, signature de l'AC vérifiée ; ni 01996 ni 02997 n'y figurent |
| Chaîne | OpenSSL et TSF la valident toutes deux. Toute l'IGC de test signe en **SHA-1** (écart E8) : TSF l'admet **sous le profil `GIE_VALIDATION` seulement** ; en recette CNDA et en production, une signature SHA-1 reste refusée |
| Chiffrement à blanc | L'objet CMS vise l'émetteur et la série du certificat de 01996 (AES-128-CBC, RSA) |
| Supabase Edge | Les ports sortants **25 et 587** sont interdits (documentation « Edge Functions limits ») : le relais SMTP du RSV doit être joignable sur un autre port — 465 en TLS implicite — ou la fonction doit tourner sur un poste raccordé |

---

## 1. Ce que TSF sait faire

| Brique | Où | Éprouvée par |
|---|---|---|
| Référentiel : BAL et numéros du § 3.1, 9 tests du § 6.9, DN v1.06 | migration `20260914090000` | suite SQL 40 |
| Société de campagne dédiée, zone message `TSF - HK INVEST` en 92-128 | `gie_campaign_configure_company()` | suite 40 (la société CNDA reste `TSF 1.0 - HK INVEST`) |
| Client LDAP, tests 5.5 et 5.6 | `ldap.ts`, `annuaire.ts` | `annuaire.test.ts` (faux annuaire local) |
| Aperçu, jeton, envoi, trace | `campagne.ts` | `campagne.test.ts` |
| Compression par test | copie de configuration | `campagne.test.ts` |
| Certificat révoqué imposé (6.9.1.2, 6.9.1.4) | `gie_campaign_certificat_impose()`, dérogation du chiffreur | suite 40, `campagne.test.ts` |
| Reconnaissance d'un 4000 et rattachement par `In-Reply-To` | `entetes.ts`, `classify_return_file` v5 | `service_4000.test.ts`, suite 40 |
| Entité chiffrée conforme à l'annexe A3-1 | `chiffrement.ts` | `chiffrement.test.ts` (déchiffrée par OpenSSL) |
| Flux en clair des tests 6.9.2 : entité A3-1 en single part, GZIP pour 6.9.2.2, sous `GIE_VALIDATION` seulement | `preparerFluxEnClair()`, `monterMessage()` | `enveloppe.test.ts`, `campagne.test.ts` |

**Ce qui n'a jamais tourné contre le réel** : le client LDAP, le client SMTP et
le client POP3. Deno n'est pas installé sur le poste de développement ; les
routes n'ont pas été exécutées, leur logique l'a été sous Node.

---

## 2. Préparation, une fois

### 2.1 Déployer

Voir la **section 7** : séquence exacte, point d'arrêt, vérifications sans flux.

### 2.2 Variables de la fonction

Aucune valeur n'est donnée ici : elles viennent du GIE et de HK INVEST.

| Variable | Valeur pour la campagne |
|---|---|
| `TELETRANSMISSION_ENV` | `GIE_VALIDATION` — exigée par les envois et les tests d'annuaire de campagne ; c'est aussi le **seul** profil sous lequel les signatures SHA-1 de l'IGC OSI de test sont admises ; sous lui, `/send` renvoie vers l'aperçu. À poser au raccordement, pas avant |
| `TELETRANSMISSION_TRANSPORT` | `smtp_cnda` |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_EXPEDITEUR`, `SMTP_CHIFFREMENT` | le relais Postfix HK INVEST (section 8) — `465` + `tls` si TSF tourne sur Supabase Edge ; `SMTP_EXPEDITEUR` = BAL technique HK INVEST |
| `POP3_HOST`, `POP3_PORT`, `POP3_USERNAME`, `POP3_PASSWORD`, `POP3_CHIFFREMENT`, `POP3_SUPPRIMER_APRES_RELEVE` | la BAL technique HK INVEST (Dovecot, `995` + `tls`) ; garder `non` pour la suppression |
| `CHIFFREMENT_CONTENU` | `cms` |
| `CHIFFREMENT_COMPRESSION` | indifférente : chaque test impose la sienne |
| `CHIFFREMENT_SUJET_ATTENDU` | `{"C":"FR","O":"GIE-SESAM-VITALE-TEST","OU":"AC-FACTURATION-TEST"}` — relevé sur les certificats réels (§ 0) |

```bash
supabase secrets set --env-file <fichier hors dépôt>
```

### 2.3 La société de campagne

La campagne tourne sur une société **dédiée**. La société de recette CNDA
(numéro d'agrément `TESTCNDA0100`) est refusée par construction, comme toute
société qui porte déjà patients, transports, factures ou lots.

1. Créer la société et son administrateur (Auth Supabase, puis `profiles` avec
   `role = 'admin'`), avec les coordonnées réelles de HK INVEST.
2. Connecté comme cet administrateur :

```sql
select public.gie_campaign_configure_company('01996@996.01.rss.fr', '992521013', 'CT');
-- type émetteur : 'TP' par défaut. Toute autre valeur est refusée
-- (campaign_value_not_confirmed) : seules celles du § 0 passent.
```

Sur un projet neuf, `supabase/scripts/campagne_amorcer.sh` enchaîne les deux
étapes, puis la sonde du transport et l'état de campagne ; il demande l'e-mail
et le mot de passe du compte à l'écran et n'envoie aucun flux.

La fonction pose : routage vers la BAL, centre `000`, mode test (certificats
VALIDATION, profil `IRISTEST/B2`), logiciel `TSF`, éditeur `HK INVEST` — donc
`TSF - HK INVEST` en positions 92-128 du type 000 —, le type 6 à la raison
sociale de l'éditeur, et **`X-SV_CHIFFREMENT` = `TESTTSF`**. Plus rien à saisir
à la main.

### 2.4 Les autorités du § 5.3

Déposer les deux certificats **remis par le GIE**, puis comparer l'empreinte
rendue à celle que le GIE publie.

```bash
curl -X POST "$FONCTION/campagne/autorite" -H "Authorization: Bearer $JETON" \
  -H "Content-Type: application/json" -d "{\"certificat\": $(jq -Rs . < ac-racine.pem)}"
curl -X POST "$FONCTION/campagne/autorite" -H "Authorization: Bearer $JETON" \
  -H "Content-Type: application/json" -d "{\"certificat\": $(jq -Rs . < ac-facturation-test.pem)}"
```

### 2.5 Les certificats révoqués des tests 6.9.1.2 et 6.9.1.4

« Les Certificats à utiliser sont ceux fournis avec le plan de tests par le GIE
SESAM-Vitale. » Ils ne figurent pas dans le PDF reçu (Q2).

```bash
curl -X POST "$FONCTION/campagne/certificat-revoque" -H "Authorization: Bearer $JETON" \
  -H "Content-Type: application/json" \
  -d "{\"test\":\"AUTRES_PS_2\",\"source\":\"<courriel du GIE, date>\",\"certificat\": $(jq -Rs . < revoque-02997.pem)}"
```

Même commande avec `AUTRES_PS_4`. Ils sont rangés à part : le sélecteur
ordinaire ne les voit jamais.

---

## 3. L'état, à tout moment

```bash
curl "$FONCTION/campagne/etat"  -H "Authorization: Bearer $JETON"   # prêt / manquant / exécutable
curl "$FONCTION/campagne/trace" -H "Authorization: Bearer $JETON"   # une ligne par exécution
```

La trace porte, pour chaque envoi : date et heure, test, BAL destinataire,
identifiant du fichier B2 (type 000, positions 50-55), compression, chiffrement,
certificat et empreinte, dérogation éventuelle, résultat SMTP, message de
service et son code, avis d'acheminement, statut final.

---

## 4. Déroulé, dans l'ordre

Chaque envoi part d'un **lot neuf** : le frontal refuse un rang déjà reçu.

### Test 1 — § 5.5, acquisition du certificat

- **Prérequis** : profil de campagne, autorités du § 5.3 installées, accès
  sortant à `annuaire.sesam-vitale.fr:389` (le nom se résout ; la connexion n'a
  pas été essayée).
- **Aperçu** (n'ouvre rien) :
  `curl "$FONCTION/campagne/annuaire?test=ANNUAIRE_CERTIFICAT&bal=01996@996.01.rss.fr" -H "Authorization: Bearer $JETON"`
- **Exécution** :
  `curl -X POST "$FONCTION/campagne/annuaire" -H "Authorization: Bearer $JETON" -H "Content-Type: application/json" -d '{"test":"ANNUAIRE_CERTIFICAT","bal":"01996@996.01.rss.fr"}'`
  puis la même chose pour `02997@997.02.rss.fr`.
- **Attendu** : `conforme: true`, certificat importé. Si aucune liste n'est
  encore installée, le seul critère « non révoqué » est reporté au test 2, et le
  rapport le dit.
- **Preuve** : l'empreinte rendue, recoupée par `ldapsearch` (§ 5) ; la ligne de
  trace.

### Test 2 — § 5.6, liste de révocation

- **Prérequis** : AC FACTURATION-TEST installée (la signature de la liste se
  vérifie contre elle).
- **Aperçu** : `curl "$FONCTION/campagne/annuaire?test=ANNUAIRE_LCR" …`
- **Exécution** : `… -d '{"test":"ANNUAIRE_LCR"}'`
- **Attendu** : liste installée ; le rapport établit, pour chaque certificat
  installé au test 1, qu'il n'est pas révoqué.

### Test 3 — § 6.5, identifiant du logiciel de chiffrement

- **Prérequis** : `TESTTSF` posé (§ 0), transport de la section 8, tests 1 et 2 passés pour
  la BAL, un lot produit vers `01996`.
- **Lot** : `supabase/scripts/campagne_lot.sh --projet <réf.> --cas 03` — référentiel
  fictif du cahier CNDA au premier lot, puis facture, « à facturer », lot et fichier par
  les fonctions de l'application ; `--essai` fait tout et annule. Sur un projet sans seed,
  ajouter `--tarifs-recette` au premier lot : sans référentiel tarifaire, la facture est
  chiffrée à zéro (constaté le 15/09/2026). Aperçu puis envoi :
  `supabase/scripts/campagne_envoi.sh`.
- **Aperçu** :
  `curl -X POST "$FONCTION/campagne/apercu" -H "Authorization: Bearer $JETON" -H "Content-Type: application/json" -d '{"batchId":"<lot>","test":"IDENTIFIANT_LOGICIEL"}'`
  — lire `controles`, `envoi.entetes` (dont `X-SV_CHIFFREMENT`), garder `jeton`.
- **Exécution** : `… /campagne/envoi -d '{"batchId":"<lot>","test":"IDENTIFIANT_LOGICIEL","jeton":"<jeton>"}'`
- **Attendu** : l'interlocuteur Validation constate l'arrivée, l'acceptation et
  l'identifiant. Consigner : `… /campagne/confirmer -d '{"runId":"<id>","commentaire":"<qui, quand, comment>"}'`

### Test 4 — § 6.9.1.1, chiffré non compressé

Comme le test 3, avec `"test":"AUTRES_PS_1"` et un lot neuf vers `01996`.

### Test 5 — § 6.9.1.2, non compressé, certificat révoqué

1. Router la société vers la BAL imposée — les lots déjà produits pour `01996`
   restent tels quels, et le contrôle `fichier_destinataire` refuserait de les
   envoyer ailleurs :
   `select public.gie_campaign_configure_company('02997@997.02.rss.fr', '<numéro émetteur>', '<type destinataire>');`
2. Produire un lot neuf (numéro destinataire `00000002000997`).
3. **Premier envoi**, phase `revoque` : aperçu puis envoi avec
   `"test":"AUTRES_PS_2","phase":"revoque"`. L'aperçu exige que la liste
   installée nomme le certificat imposé (`revocation_constatee`).
4. Relever : `curl -X POST "$FONCTION/poll" …`. Attendu : message de service
   **4000**, statut de trace « message de service 4000 reçu … — attendu par le
   test ».
5. Reprendre la même facture dans un lot neuf — `repackage_batch()` n'accepte
   qu'un lot dont le statut est `message_de_service`, ce que le 4000 rattaché
   établit :
   `curl -X POST "$FONCTION/repackage" … -d '{"batchId":"<lot du 4000>","motif":"4000 attendu, VALID-PTV-001 § 6.9.1.2"}'`
   puis produire le fichier du nouveau lot (`build_b2_file`), comme pour tout
   lot : il porte un rang neuf, donc un identifiant de fichier neuf.
6. **Renvoi**, phase `renvoi` : aperçu puis envoi sur le nouveau lot. Il
   n'est prêt qu'après le 4000, et chiffre avec le certificat valide de
   `02997` (test 1).
7. Validation constate l'acceptation → `/campagne/confirmer`.

### Test 6 — § 6.9.1.3, chiffré compressé

Aperçu et envoi avec `"test":"AUTRES_PS_3"`. La compression vient du test :
`envoi.descriptionContenu` doit valoir `IRISTEST/B2/Z`. Aucune BAL n'est
imposée ; la société, routée vers `02997` depuis le test 5, peut y rester.

### Test 7 — § 6.9.1.4, compressé, certificat révoqué

Comme le test 5, avec `"test":"AUTRES_PS_4"`, compressé.

### Tests 8 et 9 — § 6.9.2, non chiffrés

**Demandés depuis le 15/09/2026.** Le service Validation a laissé la main à
HK INVEST (« Je vous laisse envoyer les flux que vous désirez… ») ; HK INVEST
décide le 16/09/2026 de les jouer. Migration
`20260916200000_tests_non_chiffres_demandes` : `tests_non_chiffres_demandes`
passe à `oui`, contrôle `test_demande`.

Pourquoi le frontal doit les accepter : l'annexe 1 d'ETS-DT-001 v01.52.00 ne
rend pas le 4020 « Flux non chiffré » applicable aux flux IR, et le plan attend
« le frontal accepte le flux ».

La forme vient d'ETS-DT-001 § 4.1.5, étapes 0, 1 et 4 sans les étapes 2 et 3
(chiffrement, S/MIME) : l'entité MIME de l'annexe A3-1 portée en single part.

```
Content-Description: IRISTEST/B2        (IRISTEST/B2/Z pour le test 9)
X-SV_CHIFFREMENT: TESTTSF
Content-Type: Application/EDI-consent   (tout autre type : rejet 1040)
Content-Transfer-Encoding: BASE64

<enregistrements de 128 octets bout à bout, GZIP RFC 1952 pour le test 9>
```

Aucun certificat n'est cherché ni consigné. Le mode du transport
(`CHIFFREMENT_CONTENU=cms`) ne change pas : c'est la copie de configuration du
test qui part en clair, et le transport ne l'honore que sous `GIE_VALIDATION`.
Hors campagne, la piste non chiffrée garde sa garde `SMTP_ENCAPSULATION`.

| Test | Code | Lot | Fichier | Compression | Chiffrement |
|---|---|---|---|---|---|
| 8 — § 6.9.2.1 | `AUTRES_PS_NC_1` | LOT-2026-015 `3e1e5b57-50a7-4ee2-9b29-01430818a9c7` | `015` | non | non |
| 9 — § 6.9.2.2 | `AUTRES_PS_NC_2` | LOT-2026-016 `46702431-2736-41b7-881b-03d798d7cc74` | `016` | oui | non |

Les deux lots partent vers `02997@997.02.rss.fr` (routage courant, aucune BAL
imposée). Migration et v7 déployées le 16/09/2026 ; contrôles de la base verts pour les deux lots. Aperçu puis envoi :

```bash
./supabase/scripts/campagne_envoi.sh --projet <réf.> --lot 3e1e5b57-50a7-4ee2-9b29-01430818a9c7 --test AUTRES_PS_NC_1 --enchainer
./supabase/scripts/campagne_envoi.sh --projet <réf.> --lot 46702431-2736-41b7-881b-03d798d7cc74 --test AUTRES_PS_NC_2 --enchainer
```

**Envoyés le 16/09/2026** (heure de Paris), aperçus tout verts, relais
`smtp60.rsv.rss.fr`, IP absente de `zen.spamhaus.org` :

| Test | Fichier | Sujet | Envoi | Serveur du GIE | Taille | Exécution |
|---|---|---|---|---|---|---|
| 8 — § 6.9.2.1 | 015 | `IR/00000992521013/2026091620032430110/00001` | 22:03:25 | accepté (`862888B0009A`) | 2 552 octets | `bd92d25d-bfaa-47c9-8f1e-3355b2292c1f` |
| 9 — § 6.9.2.2 | 016 | `IR/00000992521013/2026091620042371463/00001` | 22:04:23 | accepté (`D8F198F0008E`) | 1 118 octets, compressé | `106edc20-da64-4555-b8db-27d3fcf76112` |

Critère de réussite : aucun rejet, acceptation constatée par Validation.

Écart de journal, sans effet sur le flux : `transmissions.smtp_headers`
consigne la description de l'enveloppe (`IRISTEST/B2`) sans le suffixe `/Z`
réellement émis (tests 6 et 9) ; la trace de campagne, elle, porte
`IRISTEST/B2/Z`. À corriger après la campagne.

### Dernier flux — N° de certification GIE (chiffrement de transport)

`HKIN#TSF#1.40#L#1.0.0` est le numéro de certification **du GIE SESAM-Vitale**
pour la validation du chiffrement de transport, porté par `X-SV_CHIFFREMENT`.
**À ne pas confondre avec le futur numéro de certification CNDA** : il ne sert ni
de numéro d'agrément du type 000, ni de zone message, ni de référence CNDA.

**Réponse du service Validation, 17/09/2026** (Cyril THOMAS) : « Je vous
confirme la bonne réception des flux et leurs validités » (013, 014, 015, 016),
puis « voici votre N° de certification qui devra être renseigné dans l'entête
SMTP : `HKIN#TSF#1.40#L#1.0.0`. Suite à l'envoi d'un dernier flux valide avec ce
numéro, je vous transmettrais votre certificat de test. »

Migration `20260917090000_numero_certification` :

- `identifiant_logiciel_chiffrement` passe de `TESTTSF` au numéro, source citée ;
- la contrainte de forme de `companies.gie_encryption_software_id`, posée le
  03/09 sans format documenté (`[A-Za-z0-9._-]`), admet `#` ; espace,
  deux-points et fin de ligne restent refusés.

Puis, dans l'ordre :

1. `db push` ;
2. rejouer `gie_campaign_configure_company('02997@997.02.rss.fr', '992521013', 'CT')`
   en administrateur de la société de campagne : elle lit le paramètre ;
3. aperçu du test § 6.5 sur LOT-2026-017 (`b5e0e36a-0760-45c3-ad28-c5a6643d7b4d`,
   fichier 017, 02997) — l'aperçu doit montrer
   `X-SV_CHIFFREMENT: HKIN#TSF#1.40#L#1.0.0` —, puis envoi :

```bash
./supabase/scripts/campagne_envoi.sh --projet <réf.> --lot b5e0e36a-0760-45c3-ad28-c5a6643d7b4d --test IDENTIFIANT_LOGICIEL --enchainer
```

4. informer Validation, qui transmet le certificat de test.

**Fait le 17/09/2026** (heure de Paris) : migration poussée, société reconfigurée
(`HKIN#TSF#1.40#L#1.0.0`), aperçu tout vert. Le fichier 017 est parti **deux
fois** — la commande d'envoi a été lancée deux fois ; le premier envoi est la
référence :

| Envoi | Sujet | Serveur du GIE | Exécution | Journal |
|---|---|---|---|---|
| 10:07:05 | `IR/00000992521013/2026091708070534061/00001` | accepté (`22A098B00423`) | `dc0f06f3-1351-4153-88f9-902b44fecac2` | consigné |
| 10:08:21 | `IR/00000992521013/2026091708082186593/00001` | accepté (`2FC4A8F000B6`) | `f0f7f87f-8d6a-4c7b-bdae-6d8f4f42cb95` | refusé : `already_transmitted` |

Écart constaté, à corriger avec l'accord de HK INVEST : l'anti-doublon du
journal ne joue qu'APRÈS le dépôt SMTP. `/campagne/envoi` devrait refuser, avant
tout dépôt, un lot qui porte déjà une transmission acceptée — le jeton de
l'aperçu, lui, ne change pas après un envoi.

---

## 5. Preuve croisée de l'annuaire

La même requête par l'outil de référence ; l'empreinte doit être celle que
TSF a rendue (format OpenSSL).

```bash
ldapsearch -x -LLL -o ldif-wrap=no -H ldap://annuaire.sesam-vitale.fr:389 \
  -b 'cn=02997@997.02.rss.fr,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr' \
  -s base '(objectClass=*)' userCertificate \
  | sed -n 's/^userCertificate[^:]*:: //p' | base64 --decode \
  | openssl x509 -inform DER -noout -fingerprint -sha256
```

Pour la liste : DN `cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr`,
attribut `certificateRevocationList`, et `openssl crl -inform DER -noout -fingerprint -sha256`.

---

## 6. À obtenir avant le premier envoi

Chaque point : ce qui bloque, ce qui est vérifié, les options, la recommandation.

**Q1 — Identifiant du logiciel de chiffrement.** Tranché : `TESTTSF` (§ 0).

**Q2 — Certificats révoqués « fournis avec le plan de tests ».**
Reçu le 15/09/2026 : un seul certificat, pour les tests 5 et 7 —
`CN=02997@997.02.rss.fr`, série `B7`, SHA-256
`35:F8:AD:44:97:96:D2:07:6B:81:82:EC:A1:60:DA:87:65:6A:19:0E:B9:A0:6F:CF:14:20:69:94:81:2C:A0:14`,
signé par l'AC FACTURATION-TEST de l'annuaire (vérifié, sha1WithRSA). Voir Q7.

**Q7 — Ce certificat est expiré et n'est plus dans la liste de révocation.**
Bloque les tests 5 et 7, pas les tests 1 à 4. Vérifié le 15/09/2026 : fin de
validité le 30/01/2026 ; la liste de l'AC FACTURATION-TEST publiée le
14/09/2026 (25 entrées) ne nomme pas `B7` — une AC retire d'ordinaire un
certificat expiré de sa liste. TSF refuse donc les deux contrôles de la phase
`revoque` : `revocation_constatee` (la liste ne le nomme pas) et
`chiffrement_a_blanc` (la dérogation n'écarte que « non révoqué », pas les
dates). Options : un certificat révoqué encore valide et inscrit dans la
liste ; ou chiffrer avec celui-ci malgré l'expiration, le frontal ne sachant
plus déchiffrer et renvoyant le 4000 — ce qui supposerait d'étendre la
dérogation aux dates, pour ce seul certificat imposé. **Recommandation** : le
demander au service Validation avant de toucher au code (`TODO_GIE_VALIDATION`).

**Q3 — Certificats de l'AC Racine et de l'AC FACTURATION-TEST (§ 5.3).**
N'est plus bloquant. Vérifié le 14/09/2026 : l'annuaire les publie, et la
chaîne qu'ils forment valide les certificats des BAL et la liste de révocation
(§ 0). **Recommandation** : les installer depuis l'annuaire et faire confirmer
leurs deux empreintes SHA-256 par l'interlocuteur Validation, à l'occasion.

**Q4 — Numéro émetteur et type destinataire.** Tranché : `992521013`, `TP`,
`CT` (§ 0). Le premier test dira si le numéro passe ; son ajout au frontal est
a priori inutile en IRIS/B2 (réponse du 15/09/2026).

**Q5 — Sujet attendu du certificat.**
Tranché par le certificat réel : `C=FR, O=GIE-SESAM-VITALE-TEST,
OU=AC-FACTURATION-TEST` (§ 0), alors que les documents écrivaient
`O=SESAM-VITALE` (§ 3.2), `O=SESAM-VITALE-TEST-2034` (§ 5.5) et
`O=GIE-SESAM-VITALE` (ETS-DT-001 § 6.2.4). Non bloquant.

**Q6 — Profil `IRISTEST/B2`.** Confirmé par le service Validation le 15/09/2026.

**Côté HK INVEST** : le transport auto-hébergé de la section 8. L'accès à
`annuaire.sesam-vitale.fr:389` est, lui, vérifié.

---

## 7. Déploiement (HK INVEST l'exécute)

Périmètre : les deux migrations de campagne et la fonction `teletransmission`.
Aucun `db reset`, aucun `--include-all`, aucun `--include-seed`, aucun
`--no-verify-jwt`, **aucun `secrets set`** : `TELETRANSMISSION_ENV` reste tel
quel, donc le profil `GIE_VALIDATION` — et la tolérance SHA-1 — restent inactifs
jusqu'au raccordement. L'application iOS n'appelle pas cette fonction.

```bash
git status --short && git log --oneline -1          # arbre propre, bon commit
./supabase/scripts/run_tests.sh                     # toutes les suites, base jetable locale
supabase login                                      # la CLI s'authentifie (vous seul)
supabase link --project-ref <réf. du projet>        # lie le dépôt, n'écrit rien
supabase migration list                             # lecture seule
supabase db push --dry-run                          # ce qui serait appliqué, sans l'appliquer
supabase db push                                    # applique les migrations listées
supabase functions deploy teletransmission          # cette fonction seule
```

**Point d'arrêt après `--dry-run`** : seules `20260914090000` et `20260914140000`
doivent apparaître. Toute autre migration en attente (B2 antérieure, SEFi,
PEC+) : ne pas pousser. `db push` ne sait pas n'en appliquer qu'une partie.

**Fait le 15/09/2026, sur un projet neuf** retenu comme environnement de la
campagne (données fictives seulement) : toutes les migrations étaient en
attente, elles ont été poussées ensemble, **sans seed** — il n'y a donc ni
société CNDA ni compte de démonstration, et la requête `TESTCNDA0100`
ci-dessous ne rend rien. Le premier `db push` a échoué sur
`20260903150000_delivery_notices` (valeur d'énumération employée dans sa
propre transaction) ; `20260903145000` la valide avant, et les tests
appliquent désormais chaque migration en une transaction, comme `db push`.
Fonction `teletransmission` déployée avec `--use-api` (sans Docker),
`verify_jwt` actif.

Redéploiements de la fonction pendant la campagne, chacun après un retour réel :

| Version | Date | Motif | Commit |
|---|---|---|---|
| v4 | 15/09/2026 | Chiffrement RSA sans `node:crypto` (« Invalid key type » sous Deno) | `rsa.ts` |
| v5 | 15/09/2026 | Message de service 2030, OFFSET=128 : enregistrements transmis bout à bout, sans saut de ligne | `c2f1361` |
| v6 | 15/09/2026 | Tests 6.9.1.2 et 6.9.1.4 : la dérogation admet le certificat imposé périmé, que son AC a retiré de sa liste (Q7) | `e247147` |
| v7 | 16/09/2026 | Réponse vide d'une fonction SQL `returns void` (HTTP 500 de `/campagne/confirmer`) ; flux en clair des tests 6.9.2, avec la migration `20260916200000` | `42aa135`, `47024e8` |

Le certificat `B7` est enregistré pour `AUTRES_PS_2` et `AUTRES_PS_4`
(`import_gie_campaign_revoked_certificate`, 15/09/2026).

Envois du 15/09/2026 (heure de Paris), relais `smtp60.rsv.rss.fr` :

| Test | Lot / fichier | Envoi | Serveur du GIE | Retour du frontal |
|---|---|---|---|---|
| 3 § 6.5 | 001 | 16:58:59 | accepté | 1062 (sujet sur 9 caractères) |
| 3 § 6.5 | 004 | 18:10:57 | **refusé** 554 5.7.1 (IP listée Spamhaus CSS) | — |
| 3 § 6.5 | 007 | 21:29:52 | accepté (`6F9D88A00085`) | 2030, OFFSET=128 (sauts de ligne) |
| 3 § 6.5 | 008 | 21:54:52 | accepté (`E8FD28B000AF`) | aucun ; confirmation demandée à Validation |
| 4 § 6.9.1.1 | 005 | 22:32:09 | accepté (`A50328F0009A`) | aucun |
| 6 § 6.9.1.3 | 006 | 22:32:29 | accepté (`880568B000B1`) | aucun |

Puis la société de campagne a été routée vers `02997@997.02.rss.fr`
(`gie_campaign_configure_company`), et les lots des tests 5 et 7 produits :
LOT-2026-009 (`51da0fa0-394f-4cab-92a9-fd99d9732fd2`, `AUTRES_PS_2`) et
LOT-2026-010 (`d54acfaf-8ea8-451d-be81-6eaa205c042e`, `AUTRES_PS_4`), numéro
destinataire `00000002000997`.

| Test | Lot / fichier | Envoi | Serveur du GIE | Retour du frontal |
|---|---|---|---|---|
| 5 § 6.9.1.2 `revoque` | 009 | 22:51:45 | accepté (`BE8248B00429`) | 4000 signé à 22:52:21, attendu |
| 7 § 6.9.1.4 `revoque` | 010 | 22:52:29 | accepté (`A9A858A00537`) | 4000 signé à 22:53:02, attendu |

Les deux 4000 sont arrivés signés (`smime-type=signed-data`) et la relève les
a classés « inconnu ». Migration `20260915220000_message_service_signe`
(commit `1258db7`), poussée le 15/09/2026 : un message de service signé se
reconnaît à son code rejet (RG_PR602) quand il cite l'un de nos envois
(RG_PR601). Les deux retours déjà importés restent « inconnu » (immuables) :
le premier envoi est rejoué sur LOT-2026-011 (`d08c3177-bec7-40a3-a8c6-d54a4a736ff2`,
test 5) et LOT-2026-012 (`cae9c972-326a-46e2-834d-1fc3ee9be176`, test 7).

**Réponse du service Validation, 16/09/2026 14:15** (Cyril THOMAS) :
fichiers 008 (§ 6.5, balise `X-SV_CHIFFREMENT=TESTTSF` identifiée), 005
(§ 6.9.1.1) et 006 (§ 6.9.1.3, `CMT=IRISTEST/B2/Z`, « le Z identifie la
compression ») **acceptés et en accord avec les informations fournies** ;
fichiers 011 (§ 6.9.1.2) et 012 (§ 6.9.1.4) : « Ok, erreur 4000 ». Les 4000
multiples ne posent pas de problème. Reste le renvoi des tests 5 et 7 avec le
certificat valide ; le GIE délivrera ensuite le numéro de certification, pour
un dernier test valide. Confirmations à consigner par
`campagne_confirmer.sh`.

Entre-temps, le lot 004 n'a jamais atteint le frontal : l'IP du serveur était
inscrite sur la liste CSS de Spamhaus (`554 5.7.1 … blocked using
zen.spamhaus.org`), consultée par `smtp60.rsv.rss.fr`. L'inscription était
levée à 19:01 UTC. Avant tout envoi : `dig +short
37.168.172.163.zen.spamhaus.org` depuis le serveur doit ne rien rendre.

`20260914090000` porte aussi `classify_return_file` v5 (reconnaissance des 4000 par
leurs en-têtes) : module de retours, comportements existants inchangés
(suites 24, 30, 35, 40).

**Vérifications après déploiement, sans aucun flux** (éditeur SQL, lecture seule) :

```sql
select version from supabase_migrations.schema_migrations
 where version in ('20260914090000', '20260914140000');            -- 2 lignes
select cle, valeur from public.gie_campaign_parameters order by cle;  -- TESTTSF, 992521013, TP, CT, 01996…
select count(*) from public.gie_campaign_tests;                       -- 9
select count(*) from public.gie_vl_mailboxes;                         -- 3
select id, source from public.gie_directory_endpoints
 where environment = 'VALIDATION';                                    -- v1.06
select name, b2_software_name, b2_agreement_number, gie_encryption_software_id,
       b2_settings ->> 'campagne' as campagne
  from public.companies where b2_agreement_number = 'TESTCNDA0100';   -- TSF 1.0, TESTCNDA0100, '', null
select count(*) from public.gie_campaign_runs;                        -- 0
```

Puis, avec un jeton d'utilisateur, en `GET` uniquement : `supabase functions list`
(fonction à jour) ; `GET /teletransmission/config` (transport inchangé) ;
`GET /teletransmission/campagne/annuaire?test=ANNUAIRE_LCR` (aperçu sans
connexion : DN v1.06, commande `ldapsearch`, contrôle
`environnement_gie_validation` **rouge** — profil inactif, SHA-1 non admis) ;
`GET /teletransmission/campagne/etat`.

Retour arrière, avant toute exécution de campagne seulement :
`supabase/rollback/20260914140000_…sql` puis `…/20260914090000_…sql`, suivis de
`supabase migration repair --status reverted <version>`.

---

## 8. Transport auto-hébergé HK INVEST, sans OCT

Configuration complète (Postfix, Dovecot, OpenDKIM, nftables, fail2ban, DNS,
installation par étapes, tests non destructifs) :
[`infra/transport-hk-invest/`](../infra/transport-hk-invest/README.md). Côté TSF,
`GET /campagne/sonde-transport` éprouve le relais et la BAL — authentification
seulement, aucun `MAIL FROM`, aucun `RETR`.

TSF → Postfix HK INVEST → `smtp60.rsv.rss.fr:25` ; retours → MX HK INVEST →
Dovecot → relève POP3 de TSF. Admis par ETS-DT-001 § 2.3 (« réseaux banalisés
avec service de messagerie Internet ») ; **aucune modification du B2 ni du
transport** : le client SMTP de TSF s'authentifie toujours, d'où le relais
HK INVEST, et la relève reste POP3.

| Constat (14/09/2026, lecture seule) | Conséquence |
|---|---|
| MX de `996.01` et `997.02.rss.fr` : `smtp60.rsv.rss.fr` → 31.44.208.128 (Docapost), sans PTR | remise sur ce MX |
| Rien sur 465, 587, 443 depuis Internet ; port 25 non testable depuis le poste de dev (bloqué par son fournisseur) | port 25 seul, à éprouver depuis le serveur HK INVEST |
| `rsv.rss.fr` publie un SPF (31.44.208.129 à .140) | les passerelles RSV émettent vers Internet : retours possibles vers un MX HK INVEST |
| ETS-DT-001 § 4.1.6.1 : `From` = « l'adresse du partenaire de santé émetteur » ; § 5.1.4 : les retours vont à cette adresse | la BAL technique HK INVEST est à la fois expéditrice et boîte de retour ; rejet 1080 si sa forme est incorrecte |
| ETS-DT-001 n'exige pas de TLS sur le canal (le chiffrement S/MIME est l'exigence) | STARTTLS opportuniste côté Postfix |
| 15/09/2026, depuis l'instance Scaleway HK INVEST, EHLO puis QUIT : `220 smtp-docaposte.rss.fr ESMTP Postfix` ; DSN et SIZE 20 Mo annoncés, **pas de STARTTLS** | remise possible depuis une IP Internet ; en clair sur le canal, le contenu étant chiffré S/MIME. L'acceptation au `RCPT TO` n'est pas éprouvée |

Prérequis :

1. ~~Depuis le serveur Linux HK INVEST, sans rien envoyer : connexion au MX du
   RSV, EHLO, puis `QUIT`.~~ Fait le 15/09/2026 (ligne ci-dessus).
2. Confirmation du service Validation : remise directe acceptée depuis l'IP
   HK INVEST, sans déclaration préalable, retours envoyés à l'adresse `From`.
   **Obtenue le 15/09/2026** pour l'IP (aucune déclaration) ; le 4000 est
   renvoyé, pas les RSP (§ 0, seconde réponse).
3. Serveur Linux à IPv4 fixe, port 25 ouvert en sortie et en entrée.
4. Domaine HK INVEST : MX, PTR (IP → nom annoncé au `HELO`), SPF, DKIM ; DMARC
   recommandé.
5. Postfix : soumission authentifiée pour TSF (465 TLS si TSF reste sur Supabase
   Edge), DSN ; Dovecot : POP3S 995.
6. Lieu d'exécution : Supabase Edge (465 + 995, les ports 25 et 587 y étant
   interdits) ou la fonction sur le serveur Linux lui-même.
