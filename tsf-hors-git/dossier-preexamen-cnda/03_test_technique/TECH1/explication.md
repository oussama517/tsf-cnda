# Test technique 1 — gestion des messages de service

Cahier de tests v03.00.00, page 42. Références : ETS-DT-001, ETS-DT-003, volet technique des tests à distance.

## Ce que demande le cahier

1. Réaliser une facture.
2. La mettre en lot et en fichier.
3. Remplacer le numéro d'émetteur (Type 0, positions 6-19) par « XXXXXXXXXXXXXX ».
4. Transmettre le flux.
5. Récupérer dans la BAL de l'émetteur le message de service **2111** retourné.
6. **Fournir la copie d'écran montrant la récupération de ce message et son intégration dans le logiciel.**
7. **Expliquer la gestion de ce type de retour.**

## Traçabilité

| Facture | Lot | ID fichier | Envoi | Sujet SMTP | Message de service reçu |
|---|---|---|---|---|---|
| F-2026-014 (facture du cas 01, validée le 18/09/2026) | LOT-2026-012 | 012 | 18/09/2026 20:10:47 UTC, relais « 250 2.0.0 Ok: queued as 6B24B2172B » | IR/00000992521013/2026091820104739931/00001 | reçu le 18/09/2026 à 20:12:36 UTC (Frontal 22:11:48 heure de Paris) : 2111, « T000 : numero emetteur non numerique », rattaché au lot et à la facture |

## Gestion du retour par TSF

**Envoi.** Le fichier du lot LOT-2026-012 est dérivé par le serveur : seul le numéro
émetteur du type 000 (positions 6 à 19) est remplacé par XXXXXXXXXXXXXX ; le fichier du lot
lui-même n'est pas modifié. Avant la remise, TSF vérifie que l'altération ne touche que ces
quatorze caractères, que le lot n'a jamais été transmis, et que la base pourra consigner
l'envoi. Le message garde son sujet réel (IR/00000992521013/…/00001) : c'est lui que le
Frontal citera. L'envoi est consigné avec l'empreinte du fichier altéré
(8ca26ae0…), et le lot devient « envoyé » : il ne pourra jamais partir en envoi réel.

**Relève.** La boîte de retour est relevée en POP3 toutes les dix minutes, sans rien y
supprimer. Chaque message est enregistré tel quel (brut, en-têtes compris) avant toute
analyse ; son empreinte est vérifiée.

**Classement et rattachement.** Un message dont la description de contenu commence par
« SERVICE » est un message de service (ETS-DT-001 RG_PR600) ; son code rejet est lu dans le
quatrième sous-champ du sujet (RG_PR602). Il est rattaché au lot par l'In-Reply-To, qui cite
le sujet du message aller (RG_PR601), puis à la facture du lot.

**Intégration et conduite à tenir.** Le retour apparaît dans le module Télétransmissions,
rubrique « Retours reçus », rattaché au lot, avec son contenu brut. L'utilisateur le
« prend en compte » ; il est alors marqué « Intégré au logiciel ». Un 2111 signale un numéro
émetteur non numérique : le lot n'a pas été accepté, la facture n'est pas payée par ce flux,
et la correction passe par un lot neuf — jamais par la réémission du même rang.

## Copies d'écran

Produites le 18/09/2026 depuis le simulateur iOS (iPhone 17) avec l'application TSF 1.0,
connectée au serveur réel sous la société de test TAXIS CNDA. Aucune retouche.

| Fichier | Ce qu'elle montre | SHA-256 |
|---|---|---|
| `captures/CNDA_TECH1_message_2111_recupere.png` | Le 2111 relevé dans la BAL, rattaché au lot LOT-2026-012, rejet décodé (T000, zone NumEmet., offset 6, valeur XXXXXXXXXXXXXX), « À traiter » | 923b933b8d04972a667b54d9743c3f7dbf82ced577522dff89540caf9caab3c5 |
| `captures/CNDA_TECH1_message_2111.png` | Le même retour après prise en compte : « Pris en compte », « Intégré au logiciel » | 79377dba4057fde6f4deeb0dd1c0c840541d5db1df6eb3ba14d6c9a42f140b52 |

Retour brut conservé : `retour/2026-09-18T201318_b547210f16d4_IR_00000992521013_2026091822114883822_2111`
(SHA-256 b547210f16d44da5663d1646bc20c424ae515a3f5d73d9e0a7cb82bce7684e8e, identique au brut
enregistré en base). Son corps, décodé :

```
[FICHIER]
DATE_REC=18/09/2026
HEURE_REC=22:11:48
[DIAG]
DATE_REJET=18/09/2026
HEURE_REJET=22:11:48
CODE_REJET=2111
LIB_REJET=T000 : numero emetteur non numerique
DESC_CHAMP=NumEmet.
VAL_CHAMP=XXXXXXXXXXXXXX
OFFSET=6
TYPE_ENR=0
MOTIF=non numerique
```
