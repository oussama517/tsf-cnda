# Sécurisation des données de facturation — traçabilité des mises à jour

Cahier de tests v03.00.00, page 44 (référence : § 2.7 SÉCURISATION des DONNÉES de FACTURATION du cahier des charges).
Le CNDA demande, pour chaque donnée ci-dessous, **l'explication de son mode de gestion et les copies d'écran associées**.

## Données selon le département d'ADS de la société de taxi
- [x] Tarif kilométrique

## Données selon l'organisme local d'Assurance Maladie dont dépend l'ADS du véhicule
- [x] Type et montant des suppléments forfaitaires
- [x] Seuil kilométrique de trajet seul

## Données nationales
- [x] Type de forfait
- [x] Tarif du forfait
- [x] Distance minimale couverte par le forfait
- [x] Coefficient aller ou retour à vide selon la plage de distance
- [x] Seuil n° 1 km aller ou retour à vide
- [x] Coefficient de majoration nuit ou dimanche / jour férié
- [x] % d'abattement selon le nombre de malades transportés
- [x] Tarif du supplément TPMR

## Historisation
- [x] Historique sur 27 mois
- [x] Impossibilité de modifier les données historisées

## Mode de gestion dans TSF

**Un référentiel unique, hors de la facturation.** Toutes ces données vivent dans une seule
table du serveur, le référentiel tarifaire. Chaque valeur y porte sa clé (tarif kilométrique,
forfait FX1…), sa portée — nationale, départementale ou par organisme local —, sa valeur,
sa source documentaire et sa période d'application (date d'effet, date de fin éventuelle).

**Qui la met à jour.** Aucun utilisateur de TSF : les comptes des sociétés de taxi n'ont que
le droit de lecture. Une nouvelle valeur est publiée par l'éditeur, par une mise à jour
versionnée du serveur (migration), avec sa source et sa date d'effet. Elle s'ajoute ; elle ne
remplace rien.

**Comment elle s'applique.** Le moteur de tarification choisit, pour chaque trajet, la valeur
en vigueur à la date de prise en charge, de la plus spécifique à la plus générale :
organisme local de l'ADS du véhicule, puis département d'ADS, puis national. Aucune de ces
données ne se saisit ni ne se force au moment de la facturation : les montants et le prix
unitaire du kilomètre qu'écrivent la facture, le flux B2 et le 606b viennent de ce
référentiel.

**Où la trace se lit.** L'écran « Sécurisation des données » (module Télétransmissions)
présente chaque donnée du § 2.7 dans les trois familles du cahier, avec toutes ses valeurs :
portée, montant ou coefficient, pastille « En vigueur », date d'effet et source.

**Historique.** L'écran rend toute valeur en vigueur à un moment quelconque des 27 derniers
mois — depuis le 18 juin 2024 à la date des captures. Une valeur remplacée reste affichée,
avec sa période d'application.

**Protection des données historisées.** Dès que sa date d'effet est atteinte, une valeur a
pu tarifer une facture transmise : le serveur refuse alors d'en changer le montant, la portée
ou la date d'effet, et de la supprimer. Le contrôle est un déclencheur de la base, appliqué à
tous les comptes, y compris celui de l'éditeur ; seule la date de fin se fixe, une fois, quand
une nouvelle valeur prend le relais. Le cadenas de l'écran le signale sur chaque valeur. Le
test automatisé n° 14 du logiciel vérifie ce refus à chaque version.

## Point d'attention

Plusieurs valeurs nationales portent la source « Annexe 30 V2 du 26/09/2025 — valeurs
d'exemple », et celles de Paris (75 / 751) la mention « Valeur de démonstration TSF, sans
portée conventionnelle ». Les cas du cahier n'utilisent que l'Isère (38 / 381) et la Drôme
(26 / 261), dont les tarifs kilométriques sont sourcés sur la convention-cadre du 29/07/2025
et les suppléments et seuils sur le mémento du cahier v03.00.00. Ces libellés sont affichés
tels qu'enregistrés : une valeur historisée ne se réécrit pas, même pour corriger sa source.

## Copies d'écran

Produites le 18/09/2026 depuis le simulateur iOS (iPhone 17) avec l'application TSF 1.0,
connectée au serveur réel sous le compte de la société de test TAXIS CNDA. Aucune retouche.

| Fichier | Donnée | Ce que montre la capture | SHA-256 |
|---|---|---|---|
| `captures/CNDA_SECU_tarif_km.png` | Tarif kilométrique | par département d'ADS (26, 38, 42, 69, 75) | c5bc59174989c843bd3817bd430e383e605df61b1ac7f31af4e02113901439e1 |
| `captures/CNDA_SECU_supplements.png` | Type et montant des suppléments forfaitaires | suppléments n° 01 et 02 par organisme local (261, 381, 691, 751) ; le n° 03 figure sur la capture suivante | 73110335dc38b006ad0ccc4ad4b5a583da46a8bcfa1ee51c211d17bbd5745845 |
| `captures/CNDA_SECU_seuil_trajet_seul.png` | Seuil kilométrique de trajet seul | national et par organisme local ; le supplément n° 03 en haut d'écran | 9252d137a001cca57673dda6859a0361c1f4e383e06fbd3937137e75f69c778f |
| `captures/CNDA_SECU_type_forfait.png` | Type de forfait | FX1 (prise en charge) et FX2 (Grande Ville), codes d'acte du flux B2 | 0a0343bc71b1198bc9d4a608b0c25e6cbeb402f74b8d4f50e0ceed497033bc29 |
| `captures/CNDA_SECU_tarif_forfait.png` | Tarif du forfait | 13,00 € (FX1) et 28,00 € (FX2) | 59e7cd8541302051e3dd09b9c80babb44a0ccea1cf130283b7b27139ecee229b |
| `captures/CNDA_SECU_distance_forfait.png` | Distance minimale couverte par le forfait | 4 km | db30bd5e7917c184d72b1c27f5c69092be25509b6db7d353efaf6fef57650172 |
| `captures/CNDA_SECU_coef_vide.png` | Coefficient aller ou retour à vide selon la plage de distance | 0,25 en deçà du seuil, 0,5 au-delà | e83b1a055bf3134231a494c1e4d140f67281b6aa7b5db8b53e4ab10988eb5d11 |
| `captures/CNDA_SECU_seuil_vide.png` | Seuil n° 1 km aller ou retour à vide | 50 km | 3b08a0548b5fd61244b05e054a8476aaba2816ac85a305b5625596144ac7a442 |
| `captures/CNDA_SECU_majoration.png` | Coefficient de majoration nuit ou dimanche / jour férié | 50 % de nuit, 50 % dimanche, jour férié et samedi après-midi | 677a867f65f1ac910381cc1491e6ee2d57faea643eba8a9fa10740918f246d52 |
| `captures/CNDA_SECU_abattement.png` | % d'abattement selon le nombre de malades | 23 % (2), 35 % (3), 37 % (4 et plus), 5 % trajet seul au-delà du seuil | 4b638785391d4213408d95f2bb1a2c749b9de959d8b3c9e5e9efebca14a29e05 |
| `captures/CNDA_SECU_tpmr.png` | Tarif du supplément TPMR | 30,00 € ; en bas de liste, même écran que l'abattement | 4b638785391d4213408d95f2bb1a2c749b9de959d8b3c9e5e9efebca14a29e05 |
| `captures/CNDA_SECU_historique_27_mois.png` | Historique sur 27 mois | fenêtre affichée : toute valeur en vigueur depuis le 18 juin 2024 | dfbdb01077b0f466bed5a516417d24888b1a8b51a0cecca2bf8c86c1515feecd |
| `captures/CNDA_SECU_historise_non_modifiable.png` | Impossibilité de modifier les données historisées | légende du cadenas et cadenas sur chaque valeur ; même en-tête que la capture précédente | dfbdb01077b0f466bed5a516417d24888b1a8b51a0cecca2bf8c86c1515feecd |
