# Questions au support CNDA — package Facturation B2 Nouvelle Convention Taxis v03.00.00

Destinataire : support.cnda@assurance-maladie.fr (cahier de tests, p. 8).
Éditeur HK INVEST — logiciel TSF 1.0 — n° de facturation de test 992521013.
Rédigées le 18/09/2026. **Rien n'est envoyé sans accord.**

Chaque question porte sur une donnée que le cahier de tests ne fournit pas, ou fournit de deux façons contradictoires. En attendant la réponse, les cas concernés ne sont pas saisis : aucune valeur n'est choisie à la place du CNDA.

---

## 1. Commune d'ADS du véhicule AD-002-FG (cas 05, 06, 07, 08, 09, 10, 12, 13)

- Le mémento (p. 7) donne pour AD-002-FG : n° d'ADS **380531**, code commune d'ADS **38053** (38-BOURGOIN-JALLIEU), département 38, caisse 381.
- Le cas 15 (p. 24-25) reprend « N°ADS 380531 » pour AD-002-FG.
- Les pages des cas 05, 06, 07, 08, 09, 10, 12 et 13 indiquent en revanche « COMMUNE d'ADS **38035** ».

**Question :** pour les cas 05 à 10, 12 et 13, quelle commune d'ADS faut-il porter pour le véhicule AD-002-FG : **38053**, conformément au mémento et au n° d'ADS 380531, ou **38035**, comme l'indiquent les pages de ces cas ?

---

## 2. Numéro de l'organisme complémentaire C2S (cas 15, 15 Bis, 21, 22)

- Les cas 15 (p. 24), 15 Bis (p. 26), 21 (p. 33) et 22 (p. 34) portent « C2S » et le tiers payant « TP AMO/AMC » (cas 21 : « TP AMO & TP AMC »).
- Le cahier ne fournit aucun numéro d'organisme complémentaire. La norme B2 (juin 2007) prévoit ce numéro en type 2, zone « numéro OC », positions 119 à 128 (10 caractères).

**Question :** quel numéro d'organisme complémentaire faut-il porter pour la C2S dans ces quatre cas ? S'il n'en faut pas (C2S gérée par la caisse d'affiliation 01 348 9881), quelle valeur est attendue dans la zone « numéro OC » du type 2 ?

---

## 3. Code d'exonération du cas 16 (assurance maternité)

- Le cas 16 (p. 27-28) indique « Nature d'assurance : Maternité » et « Date de maternité (DPG) : 01/02/2025 », sans code d'exonération. L'index des révisions du cahier (p. 2) précise « Cas 16 : correction de la nature d'assurance : maternité au lieu de maladie ».
- La norme B2 prévoit en type 2 la nature d'assurance (positions 77-78) et, le cas échéant, un code d'exonération du ticket modérateur.

**Question :** pour le cas 16, quelle valeur faut-il porter en nature d'assurance et en code d'exonération (ou justificatif d'exonération) ? La prise en charge à 100 % au titre de la maternité doit-elle faire l'objet d'un code d'exonération particulier ?

---

## 4. Taux de remboursement attendu en ligne 4 après le RSP 900 du 02/11/2026

- Le RSP 900 du 02/11/2026 rejette les 19 lots LOT-2026-097 à 112 et 114 à 116 au seul motif 0601 : « le taux de remboursement demandé est différent du taux de remboursement calculé ».
- Ces cas portent la nature d'assurance `10`, le justificatif d'exonération `0` et un taux `650` sur leurs lignes de type 4 tarifantes. Le cahier donne une couverture de 65 %, mais ne précise pas la valeur à transmettre dans le champ taux des lignes 4.
- Le cas 16, en maternité (`30`), est réglé à 100 % par le RSP 531 ; ses lignes 4 portent `000`. Cette différence ne permet pas de déduire la valeur attendue pour les 19 cas rejetés.

**Question :** pour les cas à 65 % sans exonération, quelle valeur exacte doit être transmise dans le champ taux des lignes de type 4 (et quel éventuel justificatif d'exonération doit l'accompagner) ? Merci de confirmer cette valeur avant toute retransmission.
