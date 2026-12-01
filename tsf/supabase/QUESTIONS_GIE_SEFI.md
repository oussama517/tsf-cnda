# Questions au Centre de Service GIE SESAM-Vitale — package SEFi Taxi DRAFT

**Émetteur** : HK INVEST — logiciel TSF v1.0, taxi conventionné, spécialité 56.
**Objet** : package SEFi Taxi DRAFT diffusé par PDT-INF-934 du 10/07/2026.
**Voie** : portail IRIS (https://portail-support.sesam-vitale.fr/).
**Échéance souhaitée** : avant le 15 septembre 2026.

Ces questions portent uniquement sur des points que la lecture du corpus diffusé ne
permet pas de trancher. Chacune indique le document et le paragraphe qui la motive.
Aucune n'appelle une réponse « à titre indicatif » : elles conditionnent des choix
d'architecture que nous ne voulons pas prendre sur hypothèse.

---

## Q1 — Documents référencés mais absents du package

PDT-INF-934 annonce huit SFG, quatre guides d'intégration et cinq WSDL. Or plusieurs
documents cités comme normatifs par ces mêmes SFG ne figurent pas dans la livraison :

| Document | Cité par | Ce qu'il porte |
|---|---|---|
| Cadre d'interopérabilité des téléservices intégrés, CI-CNAMTS-DC v1.0.2 | SEL-MP-015 § 1.2 et § 3.2 | Assertions, contextes, liaison sécurisée, niveaux de contrôle |
| SFG SCOR — PG, TT-TA, DICO | FACT-SFG-033 § 1.4 : « Seuls les documents suivants sont fournis aux éditeurs » | Toute la mécanique TT01 à TT04 et l'analyse des retours |
| Cahiers des charges d'exigences d'architecture et de sécurité TLSi | FACT-SFG-030 § 2.3 : « références précisées dans une version ultérieure » | Exigences de sécurité opposables au LPS |
| Package TLSi service transverse « bénéficiaire » | PDT-INF-934 p. 3 : « disponible sur l'espace Industriels » | WS_BS1 et WS_BS2 |
| PDT-INF-818 (avenant 11) et documentation [Goloc] | SEL-MP-015 § 2.3.1, note (*) sous EF_FTE63.22 à 63.25 | Conditions de la tarification majorée, alimentation des données GPS |
| Table des Organismes Destinataires (TOD) | FACT-SFG-032 RG_FTE286 | Code organisme destinataire du lot |

**Question.** Pouvez-vous nous confirmer, pour chacun de ces documents, la référence
exacte, la version applicable au périmètre Taxi et le canal de mise à disposition ?

---

## Q2 — Plages de numéros de lot : effet sur la facturation B2 existante

FACT-SFG-032 RG_FTE287 et FACT-SFG-035 RG_FTE591 imposent des plages de numéros de lot
selon le couple type de facturation / type de prescription :

| | Prescription papier | Prescription en ligne |
|---|---|---|
| **B2** | plages 1 et 2 — 001 à 500 | *(non prévu)* |
| **FEL** | plage 3 — 501 à 750 | plage 4 — 751 à 999 |

et précisent que « les numéros de lot doivent nécessairement être différents d'un lot à
l'autre quel que soit le destinataire ».

**Question.** Cette contrainte s'applique-t-elle aux lots B2 d'un logiciel qui ne fait
*pas encore* de FEL, ou seulement à partir du moment où le logiciel émet des FEL ?
Autrement dit : un logiciel homologué B2 seul doit-il, dès aujourd'hui, cantonner ses
numéros de lot B2 à la plage 001–500 ?

C'est le seul point du corpus SEFi qui pourrait contraindre rétroactivement une chaîne
B2 déjà stabilisée. Nous ne modifierons rien tant que la réponse n'est pas écrite.

---

## Q3 — Référence NOEMIE 531 → 580

FACT-SFG-030 § 2.4.3 indique que « la référence 531, actuellement préconisée, sera, à
terme remplacée par la référence 580 », avec des retours simplifiés et des données de
rapprochement enrichies.

**Questions.**
1. Existe-t-il un calendrier, même indicatif, pour cette bascule ?
2. La 580 sera-t-elle réservée aux retours de FEL, ou remplacera-t-elle aussi la 531
   pour les factures B2 ?
3. Les deux références coexisteront-elles pendant une période de transition — auquel cas
   un logiciel doit savoir traiter les deux simultanément ?
4. La description de la norme NOEMIE-PS 580 (positions des zones) sera-t-elle diffusée
   aux éditeurs, et sous quelle référence ?

Nous n'avons à ce jour aucune description de zone NOEMIE-PS, ni pour la 531 ni pour la
580. Nos analyseurs de retours sont écrits pour recevoir une table de positions ; ils ne
devinent aucun décalage.

---

## Q4 — Accès à la carte CPx depuis une architecture mobile

SEL-MP-015 § 3.1 exige que « le poste de travail dispose de composants permettant au
progiciel d'accéder aux cartes à puces », via « les librairies cryptographiques
(CryptoLib) de l'ANS », et § 3.2 : « pour appeler les services de facturation en ligne,
le progiciel doit obtenir les données CPx par lecture de la carte ». FACT-SFG-033
§ 2.4.1.4.1 ajoute que la transmission des PJ exige la « présence de la CPx (CDE ou CPE)
du transporteur ».

TSF est une application iOS adossée à un serveur ; le poste du transporteur est un
téléphone, sans lecteur PC/SC ni CryptoLib ANS.

**Questions.**
1. Existe-t-il une CryptoLib ou une API ANS supportée sur iOS et Android, ou un lecteur
   Bluetooth homologué pour lire une CPE/CDE depuis un mobile ?
2. À défaut, la lecture de la CPx peut-elle être réalisée sur un poste distinct, et
   l'assertion PS ainsi produite être consommée par un composant serveur qui émet
   réellement les appels SOAP ? Si oui, quelles sont les contraintes de durée de validité
   et de rejeu de l'assertion ?
3. Un mode « CPS/CPE en session » — une authentification par carte périodique plutôt
   qu'à chaque appel — est-il admis, et sous quelles conditions ?

C'est, pour nous, le point structurant : la réponse détermine si SEFi est implémentable
dans l'architecture actuelle de TSF ou s'il impose un composant poste de travail.

---

## Q5 — Périmètre exact des services attendus au 01/01/2027

PDT-INF-934 liste quatre opérations « dont les développements sont attendus au
01/01/2027 » : acquérir les informations du bénéficiaire, consulter les modalités de
prise en charge (PEC+), contrôler la recevabilité de la proposition de facture, valider
une facture en ligne. Or FACT-SFG-035 § 2.3.2 classe WS_BS1, WS_BS2 et WS_PEC1 parmi les
services **optionnels**, activables ou désactivables par le transporteur.

**Question.** Comment concilier les deux ? Les deux premiers services de la liste
PDT-INF-934 doivent-ils être *développés* (donc disponibles) tout en restant
*désactivables* par le transporteur, ou deviennent-ils obligatoires au 01/01/2027 ?

Question voisine : la case « Prise en compte : Facultative / Obligatoire / Pour
information » de PDT-INF-934 et de PDT-INF-293 n'est pas exploitable dans les PDF
diffusés — les cases sont des tracés graphiques, sans champ de formulaire. **Pouvez-vous
nous indiquer par écrit la valeur cochée sur chacune de ces deux fiches ?**

---

## Q6 — WS_PL et WS_FT1 : obligation et usage

1. FACT-SFG-031 énonce que « le transporteur doit réserver les prestations de la PEL
   avant de les réaliser ». WS_PL1, WS_PL2 et WS_PL3 ne figurent pas dans la liste des
   services optionnels de FACT-SFG-035 § 2.3.2. **Confirmez-vous que ces trois opérations
   sont obligatoires dès lors que le scénario PEL est utilisé, et sans objet en scénario
   prescription papier ?**
2. Le WSDL `SEMaFELTransport_EXP_1.1.0` expose une opération `consulter` (WS_FT1,
   « Consulter une FEL ») que SEL-MP-015 § 1.1.1 mentionne mais qu'aucune règle de
   gestion du corpus n'appelle. **Quel est son usage attendu pour un LPS Taxi, et
   est-elle dans le périmètre de certification ?**

---

## Q7 — Deux WSDL pour contrôler la recevabilité et valider

Le package livre deux contrats qui exposent tous deux `controlerRecevabilite` et
`valider` : `SEMaFELTransport_EXP_1.1.0` (commun transport sanitaire et taxi) et
`SFTR_EXP_ServiceAccueilSEFiTransport` en version 2.0.0. PDT-INF-934 indique « pour les
services contrôler recevabilité et valider voir SFTR_EXP_ServiceAccueilSEFiTransport ».

**Questions.**
1. Confirmez-vous que le contrat à implémenter pour WS_FT2 et WS_FT3 est bien
   `ServiceAccueilSEFiTransport_EXP_2.0.0`, et que `SEMaFELTransport` ne sert plus que
   pour `consulter` (WS_FT1) et `calculerMontantsPrestation` (WS_FT4) ?
2. Le fichier `SEMaFELTransport_EXP_1.1.0.wsdl` contient une adresse de service interne,
   `http://hee40c01.alcor.cnqd.cnamts.fr/MetierE7ws/SEMaFELTransport`, à côté de l'URL
   publique `https://qualiflps.services-ps.ameli.fr/lps`. Nous la considérons comme un
   résidu de fabrication et ne l'utilisons pas. **Pouvez-vous le confirmer ?**

---

## Q8 — Numéro d'autorisation SEFi et numéro d'agrément B2

SEL-MP-015 § 3.3.1 demande d'utiliser « le numéro d'autorisation de test fourni par le
CNDA lors de la signature des conditions particulières de la convention », de type « 4 »,
puis en production « le numéro d'autorisation définitif obtenu auprès du CNDA ».

**Questions.**
1. Ce numéro d'autorisation est-il distinct du numéro d'agrément B2 porté par la zone
   `numero_agrement` du type 6 (positions 61 à 72) ?
2. La procédure d'obtention est-elle indépendante de l'homologation B2, ou l'homologation
   B2 en est-elle un prérequis ?
3. Un éditeur peut-il détenir simultanément une autorisation SEFi de test et une
   homologation B2 de production ?

---

## Q9 — Tarification socle et tarification majorée

FACT-SFG-035 RG_FTE590 : « par défaut l'appel à ce service [WS_FT4] doit être activé si
la tarification majorée est appliquée ; l'appel à ce service doit être désactivé si la
tarification socle est appliquée ». Les données EF_FTE63.22 à 63.25 (distance GPS,
indicateur d'utilisation du distancier, niveau de certification GPS, numéro
d'autorisation) sont obligatoires « si le Transporteur remplit les conditions
d'application de la tarification majorée » et « ne peuvent faire l'objet d'aucune
modification manuelle ».

**Questions.**
1. Quelle est la référence du document définissant les conditions d'application de la
   tarification majorée, et est-elle diffusable aux éditeurs ?
2. Le niveau de certification GPS suppose-t-il un dispositif de géolocalisation
   lui-même certifié ? Si oui, selon quel référentiel et par quel organisme ?
3. Un logiciel qui n'applique que la tarification socle est-il conforme au 01/01/2027 ?

---

## Q10 — Date de bascule de la convention 2025-2029

FACT-SFG-030 § 2.1 : « le service SEFi ne pourra pas traiter des factures antérieures à
cette date de bascule », renvoyant à « CDC B2 TX : DATE BASCULE NOUVELLE CONVENTION-001 ».

**Question.** Quelle est la date de bascule retenue, et sous quelle référence est-elle
publiée ? Nous la traiterons comme un paramètre daté, jamais comme une constante.

---

## Q11 — Statut du package et calendrier de la version définitive

Tous les documents du corpus portent l'état **PROVISOIRE** et le package est estampillé
**DRAFT**. FACT-SFG-032, le document central, est en version 03.57 avec marques de
révision, et certains passages sont surlignés « texte à revoir ».

**Questions.**
1. À quelle date la version référencée non provisoire du corpus est-elle attendue ?
2. Un logiciel peut-il commencer ses développements sur cette version DRAFT sans risque
   de reprise majeure, ou recommandez-vous d'attendre ?
3. Une campagne de tests d'intégration SEFi Taxi est-elle prévue, et à partir de quand
   l'environnement `https://qualiflps.services-ps.ameli.fr/lps` est-il ouvert pour ce
   périmètre ?
