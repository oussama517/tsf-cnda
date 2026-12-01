# Cas NP 02 — cas non passant

Cahier de tests v03.00.00, page 39. **Aucun flux de facturation n'est attendu.** Le CNDA demande « les explications sur les contrôles mis en place par le logiciel et, le cas échéant, les copies d'écran des messages d'erreur affichés à l'utilisateur » (cahier, p. 5).

## Données du cas (cahier)

Bénéficiaire HOPITAL CNDA CINQUANTB, NIR 1 79 02 63 220 417 03, né le 01/02/1979. Nature d'assurance Maladie, sans exonération.

Un trajet le 01/07/2025 : 38-Grenoble (38185), 10h00 → 38-Bourgoin-Jallieu (38053), 11h07, 68 km. Conducteur MARTIN Jean, véhicule AD-001-EF, organisme local 381 (CPAM de l'Isère). **Refus du transport partagé : O.** Tiers payant AMO seul, 1 malade.

## Références documentaires citées par le cahier

- TIERS PAYANT CONTRE TRP partagé § 4.1
- ACTE TRACEUR TPR B2 § 4.2.2
- DESTINATAIRE DE RÈGLEMENT FACTURE TRP B2 § 4.2.2

## Contrôle mis en place par TSF

**Règle.** Le refus du transport partagé fait tomber le tiers payant : l'assuré qui refuse le
partage paie directement le transporteur, sans dispense d'avance des frais — c'est la mention
du formulaire 606b. TSF refuse donc toute facture qui porte à la fois le refus du partage et
une dispense d'avance (tiers payant AMO seul ou AMO + AMC), ou qui n'est pas en paiement
direct. La règle est un invariant de la base : un déclencheur la contrôle à chaque
enregistrement de la facture, avant la contrainte d'intégrité qui la double.

**Moment.** Dès la saisie. L'enregistrement de la facture est refusé : aucune facture n'est
créée, rien ne peut être validé, mis en lot ou transmis.

**Message affiché à l'utilisateur.**

> Le transport partagé est refusé : la dispense d'avance des frais n'est plus due. Cette facture doit être en paiement direct.

Le cas a été joué le 18/09/2026 à 17:27 UTC dans TSF 1.0, sur le serveur réel, société de test
TAXIS CNDA, depuis les données du cahier (refus du transport partagé : O ; tiers payant AMO
seul). Vérifié en base après le refus : aucune facture n'a été créée pour ce cas.

Les cas passants 17, 18 et 19 refusent eux aussi le partage, mais hors tiers payant : ils sont
acceptés. C'est la combinaison refus + tiers payant qui est refusée, pas le refus lui-même.

## Copies d'écran

Produites depuis le simulateur iOS (iPhone 17) avec l'application TSF, le scénario joué sur le
serveur réel. Aucune retouche.

| Fichier | Ce qu'elle montre | SHA-256 |
|---|---|---|
| `captures/CNDA_NP02_saisie.png` | Le cas NP 02 dans la liste des cas non passants, données du cahier, avant la saisie | 5104c5a1c646e04579996eeb54acef2737a8a64a40bdfa052409f64afea6d917 |
| `captures/CNDA_NP02_blocage.png` | La saisie refusée, avec le message affiché sous le cas | 1816dbe0239936bb712be0424ee40920e889947dcd049efa6122523bacf9f8f9 |

Aucun flux B2 : aucun envoi pour ce cas.
