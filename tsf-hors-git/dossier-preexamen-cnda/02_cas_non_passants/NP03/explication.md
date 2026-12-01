# Cas NP 03 — cas non passant

Cahier de tests v03.00.00, page 40. **Aucun flux de facturation n'est attendu.** Le CNDA demande « les explications sur les contrôles mis en place par le logiciel et, le cas échéant, les copies d'écran des messages d'erreur affichés à l'utilisateur » (cahier, p. 5).

## Données du cas (cahier)

Bénéficiaire HOPITAL CNDA CINQUANTB, NIR 1 79 02 63 220 417 03, né le 01/02/1979. Nature d'assurance Maladie, sans exonération.

Un trajet le 01/07/2025 : 38-Grenoble (38185), 10h00 → 38-Bourgoin-Jallieu (38053), 11h07, 68 km. Conducteur MARTIN Jean, véhicule AD-001-EF, organisme local 381 (CPAM de l'Isère). **Refus du transport partagé : O. Hors tiers payant (HTP). 2 malades.**

## Références documentaires citées par le cahier

- TIERS PAYANT CONTRE TRP partagé § 4.1
- NORME B2 ORDRE TYPE 4A TPR TRACEUR § 4.2.1
- ACTE TRACEUR TPR B2 § 4.2.2

## Contrôle mis en place par TSF

**Règle.** Un trajet dont le transport partagé est refusé ne transporte qu'un seul patient.
TSF signale comme anomalie **bloquante** (`transport.shared_refusal_conflict`) tout trajet
d'une facture qui porte le refus du partage avec un nombre de malades supérieur à un. Le
contrôle est exécuté par le serveur, dans le contrôle de complétude de la facture.

**Moment.** L'anomalie s'affiche dès la saisie, dans la rubrique « Contrôles du serveur ». À la
demande de validation, le serveur refuse : la facture reste en brouillon. Sans validation, elle
ne peut entrer dans aucun lot ; aucun fichier B2 ne peut être produit.

**Message affiché à l'utilisateur.**

> Validation refusée par le serveur : la facture reste en brouillon.
> • Le transport partagé est refusé : un seul patient est admis sur ce trajet

Le cas a été joué le 18/09/2026 dans TSF 1.0, sur le serveur réel, société de test TAXIS CNDA :
facture F-2026-013, préremplie depuis les données du cahier (refus O, hors tiers payant, 2
malades). Le trajet a été attesté, l'attestation de l'assuré et la signature du transporteur
recueillies, la tarification appliquée : seul le contrôle du partage restait bloquant. État
final vérifié en base : brouillon, jamais validée, aucun lot.

## Copies d'écran

Produites depuis le simulateur iOS (iPhone 17) avec l'application TSF, le scénario joué sur le
serveur réel. Aucune retouche.

| Fichier | Ce qu'elle montre | SHA-256 |
|---|---|---|
| `captures/CNDA_NP03_saisie.png` | La facture F-2026-013 sélectionnée : contrôle bloquant du partage affiché par le serveur, trajet attesté | a6ff4c7b6f72dbaaadf4334fbcba1467b9546a16c139024986a38b5fcfb7ca43 |
| `captures/CNDA_NP03_blocage.png` | La validation demandée et refusée, avec le motif du serveur | c4709692af60a8a36f4b4c5bc1235bd74347174d5151739ee953822062ac4083 |

Aucun flux B2 : aucun envoi pour ce cas.
