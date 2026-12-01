Objet : VALID-PTV-001 – HK INVEST / TSF – flux non chiffrés envoyés le 16/09 : tests § 6.9.2.1 et § 6.9.2.2

Bonjour Cyril,

Comme convenu, je vous informe des deux flux non chiffrés que nous avons envoyés ce soir vers le frontal de Validation, avec leurs caractéristiques. Les heures sont celles de Paris.

Caractéristiques communes aux deux flux :
- Expéditeur : 992521013@b2.investhk.fr
- Destinataire : 02997@997.02.rss.fr (numéro destinataire 00000002000997)
- X-SV_CHIFFREMENT : TESTTSF
- Aucun chiffrement ni certificat : message SMTP single part, Content-Type Application/EDI-consent, Content-Transfer-Encoding BASE64
- Fichier B2 : une facture de test fictive, un lot, 11 enregistrements de 128 caractères
- Type 000 : émetteur TP 00000992521013, destinataire CT 00000002000997, application TR


Test § 6.9.2.1 – Flux aller non compressé
- Envoi : 16/09/2026 à 22:03:25, accepté par smtp60.rsv.rss.fr à 22:03:25 (queued as 862888B0009A)
- Sujet : IR/00000992521013/2026091620032430110/00001
- Fichier : 992521013_LOT-2026-015.b2, identification 015
- Content-Description : IRISTEST/B2 – non compressé

Test § 6.9.2.2 – Flux aller compressé
- Envoi : 16/09/2026 à 22:04:23, accepté par smtp60.rsv.rss.fr à 22:04:24 (queued as D8F198F0008E)
- Sujet : IR/00000992521013/2026091620042371463/00001
- Fichier : 992521013_LOT-2026-016.b2, identification 016
- Content-Description : IRISTEST/B2/Z – fichier compressé en gzip

Aucun message de service n'est revenu pour ces deux flux à ce stade.

Pourriez-vous nous confirmer que le frontal a bien accepté les fichiers 015 (§ 6.9.2.1) et 016 (§ 6.9.2.2) ? Si ce n'est pas encore fait, pourriez-vous aussi nous confirmer l'acceptation des renvois 013 (§ 6.9.1.2) et 014 (§ 6.9.1.4) ?

Bien cordialement,

Souleimane Habbani
HK INVEST
