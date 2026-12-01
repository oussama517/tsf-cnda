Objet : VALID-PTV-001 – HK INVEST / TSF – flux envoyés le 15/09 : tests § 6.5 et § 6.9.1.1 à § 6.9.1.4

Bonjour Cyril,

Comme convenu, je vous informe des flux que nous avons envoyés hier soir vers le frontal de Validation, avec leurs caractéristiques. Toutes les heures sont celles de Paris.

Caractéristiques communes à tous les flux :
- Expéditeur : 992521013@b2.investhk.fr
- X-SV_CHIFFREMENT : TESTTSF
- Chiffrement : CMS enveloped-data, AES-128-CBC, clé transportée en RSA (PKCS#1 v1.5)
- Fichier B2 : une facture de test fictive, un lot, enregistrements de 128 caractères
- Type 000 : émetteur TP 00000992521013, application TR


1. FLUX ACCEPTÉS PAR LE SERVEUR DU GIE, SANS AUCUN REJET

Aucun message de service n'est revenu pour ces trois flux depuis leur envoi.

Test § 6.5 – Identifiant du logiciel de chiffrement (déjà signalé hier)
- Envoi : 15/09/2026 à 21:54:52, accepté par smtp60.rsv.rss.fr à 21:54:54 (queued as E8FD28B000AF)
- Destinataire : 01996@996.01.rss.fr (numéro destinataire 00000001000996)
- Sujet : IR/00000992521013/2026091519545253581/00001
- Fichier : 992521013_LOT-2026-008.b2, identification 008
- Content-Description : IRISTEST/B2 – non compressé
- Certificat : série 67CC3C994881F5EDDA33F19D9FC4CD2CCE0229E8, SHA-256 4A:4A:DD:7E:9A:95:E8:C8:F2:8E:55:99:E9:08:FC:93:C9:AE:29:0E:D4:94:7F:3A:AE:36:12:4E:7C:AC:EF:9D

Test § 6.9.1.1 – Chiffrement d'un flux aller non compressé
- Envoi : 15/09/2026 à 22:32:09, accepté par smtp60.rsv.rss.fr à 22:32:12 (queued as A50328F0009A)
- Destinataire : 01996@996.01.rss.fr (numéro destinataire 00000001000996)
- Sujet : IR/00000992521013/2026091520320832275/00001
- Fichier : 992521013_LOT-2026-005.b2, identification 005
- Content-Description : IRISTEST/B2 – non compressé
- Certificat : série 67CC3C994881F5EDDA33F19D9FC4CD2CCE0229E8 (même certificat que ci-dessus)

Test § 6.9.1.3 – Chiffrement d'un flux aller compressé
- Envoi : 15/09/2026 à 22:32:29, accepté par smtp60.rsv.rss.fr à 22:32:32 (queued as 880568B000B1)
- Destinataire : 01996@996.01.rss.fr (numéro destinataire 00000001000996)
- Sujet : IR/00000992521013/2026091520322872174/00001
- Fichier : 992521013_LOT-2026-006.b2, identification 006
- Content-Description : IRISTEST/B2/Z – compressé en gzip avant chiffrement
- Certificat : série 67CC3C994881F5EDDA33F19D9FC4CD2CCE0229E8 (même certificat que ci-dessus)


2. FLUX CHIFFRÉS AVEC LE CERTIFICAT RÉVOQUÉ : LE 4000 ATTENDU EST REÇU

Ces deux flux sont chiffrés avec le certificat révoqué que vous nous avez transmis (02997@997.02.rss.fr, série B7, SHA-256 35:F8:AD:44:97:96:D2:07:6B:81:82:EC:A1:60:DA:87:65:6A:19:0E:B9:A0:6F:CF:14:20:69:94:81:2C:A0:14). Le frontal a répondu à chacun par le message de service 4000 signé attendu, et notre logiciel l'a bien intégré.

Test § 6.9.1.2 – Flux non compressé avec un certificat révoqué
- Envoi : 15/09/2026 à 23:15:46, accepté par smtp60.rsv.rss.fr à 23:15:50 (queued as 242318F00504)
- Destinataire : 02997@997.02.rss.fr (numéro destinataire 00000002000997)
- Sujet : IR/00000992521013/2026091521154650084/00001
- Fichier : 992521013_LOT-2026-011.b2, identification 011
- Content-Description : IRISTEST/B2 – non compressé
- Message de service reçu à 23:16:27 : IR/00000992521013/2026091523160670938/4000

Test § 6.9.1.4 – Flux compressé avec un certificat révoqué
- Envoi : 15/09/2026 à 23:18:03, accepté par smtp60.rsv.rss.fr à 23:18:06 (queued as 5AB978B00AE2)
- Destinataire : 02997@997.02.rss.fr (numéro destinataire 00000002000997)
- Sujet : IR/00000992521013/2026091521180336741/00001
- Fichier : 992521013_LOT-2026-012.b2, identification 012
- Content-Description : IRISTEST/B2/Z – compressé en gzip avant chiffrement
- Message de service reçu à 23:18:31 : IR/00000992521013/2026091523181270939/4000

Pour information, un premier envoi de ces deux tests avait eu lieu à 22:51:45 (fichier 009) et à 22:52:28 (fichier 010). Les deux 4000 correspondants sont bien arrivés, à 22:52:20 et 22:53:02, mais notre logiciel ne reconnaissait pas encore le format signé de ce message de service. Nous l'avons corrigé, puis nous avons rejoué ces deux envois avec les fichiers 011 et 012.

Suite : nous allons renvoyer les mêmes factures, cette fois chiffrées avec le certificat valide de 02997@997.02.rss.fr, récupéré dans l'annuaire (série 61837A5BADEF8957EFB95B54362966B289E6DFD0, SHA-256 6F:77:8D:C5:4E:A1:23:DC:92:83:7C:57:F6:D9:8E:90:C5:2B:E0:6F:B9:8E:67:5F:86:A6:4F:AB:14:96:EB:8E). Je vous en informerai dès l'envoi.

Notre question d'hier sur ce certificat révoqué, expiré depuis le 30/01/2026, n'appelle donc plus de réponse : nous l'avons utilisé tel quel, et le frontal a bien renvoyé le 4000.


3. CE QUE NOUS VOUS DEMANDONS

- Pourriez-vous nous confirmer que le frontal a bien accepté les fichiers 008 (§ 6.5), 005 (§ 6.9.1.1) et 006 (§ 6.9.1.3) ?
- Pourriez-vous nous confirmer que les 4000 reçus pour les fichiers 011 (§ 6.9.1.2) et 012 (§ 6.9.1.4) correspondent bien au résultat attendu de la première étape de ces deux tests ?

Bien cordialement,

Souleimane Habbani
HK INVEST
