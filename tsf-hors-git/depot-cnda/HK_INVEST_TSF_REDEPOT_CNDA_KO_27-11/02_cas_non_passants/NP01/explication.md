# Cas NP 01 — cas non passant

Cahier de tests v03.00.00, page 38. **Aucun flux de facturation n'est attendu.** Le CNDA demande « les explications sur les contrôles mis en place par le logiciel et, le cas échéant, les copies d'écran des messages d'erreur affichés à l'utilisateur » (cahier, p. 5).

## Données du cas (cahier)

Bénéficiaire HOPITAL CNDA CINQUANTB, NIR 1 79 02 63 220 417 03, né le 01/02/1979. Nature d'assurance Maladie, sans exonération.

Deux trajets le 01/07/2025, conducteur MARTIN Jean, véhicule AD-002-FG, organisme local 381 (CPAM de l'Isère), tiers payant AMO seul, 1 malade, refus du transport partagé N :
- trajet 1 : 38-Bourgoin-Jallieu (38053), 10h00 → 26-Valence (26362), 11h16, 125 km ;
- trajet 2 : 38-Grenoble (38185), 17h00 → 38-Bourgoin-Jallieu (38053), 18h07, 68 km.

## Références documentaires citées par le cahier

- FORFAIT § 2.4.1
- ACTE TARIFANT § 3.1

## Contrôle mis en place par TSF

**Règle principale — FORFAIT-001 (cahier des charges éditeurs, § 2.4.1).** Une facture ne porte qu'un
seul type de forfait : FX1 (prise en charge et accompagnement) et FX2 (avec forfait « Grande ville »)
ne peuvent pas coexister. Dans NP 01, le trajet 2 part de Grenoble (code INSEE 38185, commune ouvrant
droit au forfait Grande Ville : FX2), alors que le trajet 1, Bourgoin-Jallieu → Valence, relève du FX1.
TSF déduit le forfait de chaque trajet de ses communes de départ et d'arrivée et refuse la facture dès
que tous les trajets n'ouvrent pas le même forfait. Le contrôle (`invoice.mixed_forfait`) est exécuté
par le serveur : c'est une anomalie **bloquante** du contrôle de complétude de la facture.

**Moment.** L'anomalie s'affiche dès la saisie, dans la rubrique « Contrôles du serveur » de la
facture. À la demande de validation, le serveur refuse : la facture reste en brouillon. Sans
validation, elle ne peut entrer dans aucun lot ; aucun fichier B2 ne peut donc être produit.

**Message affiché à l'utilisateur.**

> Validation refusée par le serveur : la facture reste en brouillon.
> • Forfaits FX1 et FX2 incompatibles : les trajets n'ouvrent pas tous droit au forfait Grande Ville, scindez la facture.

**Contrôle complémentaire (chaînage).** Dans une même journée, chaque trajet doit partir de la commune
où le précédent a déposé le patient (`transport.chain_broken`). Dans NP 01, le patient est déposé à
Valence (26362) puis repris à Grenoble (38185) : cette seconde anomalie bloquante s'affiche aussi.

La facture F-2026-012 est préremplie depuis les données du cahier, trajets attestés, attestation de
l'assuré et signature du transporteur recueillies, tarification appliquée comme pour un cas passant.
Contrôles relus sur le serveur réel le 25/11/2026 : `invoice.mixed_forfait` et `transport.chain_broken`,
tous deux bloquants. État vérifié en base : brouillon, jamais validée, aucun lot.

## Référence du contrôle

FORFAIT-001, cahier des charges éditeurs § 2.4.1 (« Forfait — trajet de base »), tel que cité par le
compte rendu de pré-examen du 25/11/2026. La liste des communes ouvrant droit au forfait Grande Ville
(12 villes de la convention-cadre et départements 92, 93, 94) est une question posée à la CNDA.

## Copies d'écran

Produites le 25/11/2026 depuis le simulateur iOS (iPhone 17), écran « Préparation CNDA », sur le serveur
réel, société de test TAXIS CNDA. Aucune retouche. Les captures du 18/09/2026 (ancien contrôle, chaînage
seul) sont conservées dans `captures/ancien_18-09/` à titre d'archive et ne sont plus à fournir.

| Fichier | Ce qu'elle montre | SHA-256 |
|---|---|---|
| `captures/CNDA_NP01_saisie.png` | La facture F-2026-012 sélectionnée : rubrique « Contrôles du serveur » avec le contrôle bloquant FORFAIT-001 (`invoice.mixed_forfait`) puis le chaînage, trajets attestés | 69673d173a53e2e0d9e6db117df09d08041504be51e38fb1edc7dbcd2d06e9a5 |
| `captures/CNDA_NP01_blocage.png` | La validation demandée et refusée : « Forfaits FX1 et FX2 incompatibles… », facture en brouillon | 5d186ad061c610a4e0b2202aa27b3fa824f0d18c31e1e07d4daa92999957ab33 |

Aucun flux B2 : aucun envoi pour ce cas.
