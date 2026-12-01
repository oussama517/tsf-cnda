# Papier 606b — corrections demandées par le CR du CNDA du 30/11/2026

Cas concernés : **15, 16, 19, 22, 23** (« Support et annexe papier : se référer aux remarques générales »).
Le cas 22 est OK côté flux mais porte la même remarque papier ; à confirmer avec le CNDA s'il doit être relivré.

## Les trois remarques générales du CNDA

1. « Les informations doivent être renseignées dans les champs prévus à cet effet (les digits doivent être renseignés dans les cases correspondantes). »
2. « Le détail des suppléments locaux doit préciser le détail de chaque trajet » (exemples de formalisme dans le cahier des charges éditeurs taxi).
3. « Le détail des suppléments locaux doit apparaître uniquement sur la facture ou sur son annexe, selon ce qui est rempli. »

## Constats sur les papiers produits le 25/11 (exemple : cas 15, `nouveaux_606b_25-11/`)

| # | Constat | Cause dans le code |
|---|---|---|
| A | Les chiffres ne tombent pas dans les cases : n° de facture (page 1 et annexe), NIR du bénéficiaire (page 1 et annexe), n° AM et RPPS du prescripteur, n° AM de l'entreprise (annexe) sont imprimés en texte continu à cheval sur les cases. | Les 278 champs du modèle AcroForm n'ont aucun indicateur « peigne » (`/Comb`, `/MaxLen`). Le NIR a 15 cases groupées 1-2-2-2-3-3-2 avec des espaces irréguliers entre groupes : un peigne à pas égal ne suffit pas, il faut placer chaque chiffre. |
| B | La date de naissance est imprimée « 01/12/1975 » dans un champ à **8 cases** (JJMMAAAA, sans barres). | `B2FormFiller` formate les dates avec `/`. |
| C | Le détail des suppléments locaux est imprimé **deux fois** : page 1 « 01 : 7,11 € » et annexe « 01 : 7,11 € ». | `B2FormFiller.swift` écrit `detail_supplements_locaux` (l. 117) et `annexe_detail_supplements_locaux` (l. 275) avec la même valeur. |
| D | Le détail ne distingue pas les trajets (« 01 : 7,11 € » pour 3 trajets). | `PrototypeB2DraftAdapter.swift` (l. 242) concatène les `supplementDetails` par « · » sans numéro de trajet. |

## Corrections à faire

### 1. Chiffres dans les cases (A, B)
- Placer chaque chiffre à l'abscisse de sa case (géométrie relevée sur les rectangles du modèle), pour : `numero_facture`, `beneficiaire_immatriculation`, `beneficiaire_date_naissance`, `assure_immatriculation`, `accident_date`, `prescripteur_numero_am`, `prescripteur_numero_rpps`, `structure_identifiant`, `annexe_numero_facture`, `annexe_immatriculation`, `annexe_entreprise_numero_am`, ainsi que les champs INSEE / FINESS des trajets.
- Date de naissance : 8 chiffres JJMMAAAA, sans « / ».
- NIR : 15 chiffres répartis sur les 7 groupes (1-2-2-2-3-3-2).
- Le nombre exact de cases de chaque champ est à relever sur le modèle (les largeurs des champs : NIR 216 pt, n° AM 119 pt, RPPS 144 pt, n° facture 119 pt).
- Les champs libres (noms, adresses, immatriculation du véhicule) restent en texte normal.

### 2. Détail des suppléments, trajet par trajet (D)
Format proposé (le cahier des charges éditeurs taxi n'est pas dans le dépôt : à valider avec ses exemples) :
`Trajet n° 1 : 01 = 7,11 € ; Trajet n° 2 : 01 = 7,11 € ; Trajet n° 3 : 01 = 7,11 €`
- Cas 15 (3 trajets, supplément 01 chacun) : 3 lignes de détail.
- Cas 16 (5 trajets, suppléments 01 et 03 sur les trajets 2 à 5) : par trajet, les deux numéros et montants (7,11 € + 11,11 €).
- Cas 19 (2 trajets, supplément 02) : 9,11 € par trajet.
- Cas 22 (aucun supplément) : détail vide partout.
- Cas 23 (aucun supplément) : détail vide partout.
- Les montants sont les tarifs de base avant abattement (déjà le cas dans la colonne « Suppl. local »).

### 3. Une seule zone de détail (C)
- Plus de 2 trajets (cas 15, 16, 19, 22) : « Transport effectué » reste vide, les trajets sont à l'annexe ; le détail est **uniquement sur l'annexe**, vide sur la page 1.
- 2 trajets ou moins (cas 23) : pas d'annexe ; le détail est **uniquement sur la page 1**.
- Modification : ne renseigner qu'un des deux champs dans `B2FormFiller.mainPageValues` / `annexValues`.

## Dépendances sur les flux (à régénérer avant les papiers)
- Les papiers doivent reprendre les **nouveaux numéros de facture** et les **nouveaux montants** après régénération des flux : le KXN change pour les cas 15, 16 et 19 (467,02 € / 851,91 € / 279,38 €, avec les indicateurs par trajet de l'Annexe 30), donc base, part organisme, part assuré et totaux aussi.
- Le cas 23 passe sur un nouveau lot (T1 à blanc) : son n° de facture change (aujourd'hui F-2026-153).
- Régénérer chaque papier à partir du même instantané que le flux, puis recalculer les SHA-256.

## Points à vérifier sur chaque papier avant livraison
- Cas 22 : trajets 2 et 3 en majoration « N » (nuit) et trajets 1 et 4 en « F », cohérents avec les traceurs NXN / NXF du flux.
- Cas 19 : refus du transport partagé coché là où il s'applique (trajet 2), case « Impossibilité de signer » alignée.
- Cas 16 : « dispense d'avance des frais » (partielle ou totale) — point resté **ouvert** depuis l'analyse du 25/11, à confirmer avec le cahier des charges (§ 10.3).
- Cas 23 : FINESS géographique du départ (690123456) dans ses cases, forfait FX2 coché.
- Aucune case ou cadre ajouté au modèle ; mêmes marges et polices que le 606b-09/2025.

## Fichiers concernés
- `tsf/TSF/Core/B2FormFiller.swift` (valeurs des champs, détail des suppléments)
- `tsf/TSF/Core/B2FormRenderer.swift` (placement des chiffres dans les cases)
- `tsf/TSF/Features/PrototypeB2DraftAdapter.swift` (construction du détail par trajet)
- `tsf/TSF/Resources/Forms/606b-09-2025-acroform.pdf` (géométrie des cases)
