# Vérification des flux B2 envoyés vs CR du CNDA du 30/11/2026

Source : `depot-cnda-complet/HK_INVEST_TSF_PREEXAM_CNDA_FINAL/` (24 flux 992508762 + 1 flux 992521013), analysés position par position
(enregistrements de 128 caractères). Référence de calcul : Annexe 30 (cas 4, 8, 9, 11, 13, 14) et cahier de tests.

## 1. T1 positions 11-16 non blanches (« 000   ») — 9 flux, tous sur les anciens lots

| Lot | Facture | Cas |
|---|---|---|
| 136 | F-2026-139 | 1 |
| 138 | F-2026-141 | 5 |
| 141 | F-2026-144 | 6 |
| 142 | F-2026-145 | 7 |
| 143 | F-2026-146 | 8 |
| 145 | F-2026-148 | 10 |
| 147 | F-2026-150 | 12 |
| 150 | F-2026-153 | 23 |
| 154 | F-2026-157 | 15 Bis |

Les lots 157 à 171 ont tous T1 11-16 à blanc : aucune erreur.
Correction : régénérer ces 9 cas avec le générateur actuel (nouveaux lots).

## 2. KXN : prix unitaire erroné — 7 flux

Cause : la majoration nuit / dimanche / férié est appliquée au total km (arrondi une seule fois) au lieu du prix unitaire arrondi au centime.
Règle de l'annexe 30 : `prix_km × (1 + coef vide)` arrondi au centime, puis `× (1 + majoration)` arrondi au centime, puis `× km facturables`
(distance − 4 km), puis abattement sur le total.
Vérifiée sur l'annexe 30 : cas 4 (95,58), 8 (63,18), 9 (79,17), 11 (59,84), 13 (51,46), 14 (135,64).

| Lot | Cas | KXN envoyé | KXN selon l'annexe 30 (tarif km 1,22 €) | Écart |
|---|---|---|---|---|
| 160 | 9 | 332,15 | 332,75 | +0,60 |
| 162 | 13 | 215,90 | 216,29 | +0,39 |
| 163 | 14 | 265,99 | 266,48 | +0,49 |
| 164 | 15 | 572,93 | **467,02** | −105,91 |
| 165 | 16 | 838,30 | **851,91** | +13,61 |
| 167 | 18 | 167,45 | 167,75 | +0,30 |
| 168 | 19 | 334,90 | **279,38** | −55,52 |

Ce sont exactement les 7 cas signalés KO KXN par le CNDA. Les autres flux KXN (cas 3, 4, 11, 17, 20, 21, 22, et les anciens lots) n'ont aucun écart.
Les valeurs du tableau sont indicatives (tarif km 1,22 € supposé) ; les montants dérivés (base remboursable, AMO, AMC, T5, T6) changent aussi.

**Mise à jour du 01/12/2026 — indicateurs par trajet.** Pour les cas 9, 13, 14 et 18, l'écart vient seulement de l'arrondi. Pour les
cas 15, 16 et 19, la comparaison avec la feuille « LISTE DES CAS ANNEXE 30 » (retour à vide et trajet seul, trajet par trajet)
montre en plus trois écarts de la bibliothèque de cas, corrigés par la migration `20261201100000` :
- **cas 15** : le trajet 3 (4 patients) n'est pas « trajet seul » (abattement 37 %, traceur AB4 au lieu d'AB0) ;
- **cas 16** : retour à vide sur les trajets 3 et 5, et non 4 et 5 ;
- **cas 19** : retour à vide sur un seul trajet (RX1 en quantité 01), et non sur les deux.
Avec la seule correction d'arrondi, ces trois cas auraient donné 573,50 / 838,76 / 335,50 € : ces valeurs sont donc à ne plus utiliser.

## 3. Cas 19 (lot 168) : TPR — quantité d'actes et base de remboursement

Envoyé : `TPR` quantité `02`, prix unitaire `0000002`, base `0000004`.
Attendu (Annexe 30, « TP CONTRE TP CAS 3 », 2 trajets) : quantité `01`, dénombrement `02`, prix unitaire `0000002`, base `0000002`.
Les autres traceurs (AB*, NXN, NXF, RX1) gardent bien quantité = n et base = 2n comme dans l'annexe.

## 4. Papier (606b) — hors périmètre de cette vérification
Cas 15, 16, 19, 22, 23 : remarque générale du CNDA (chiffres dans les cases, détail des suppléments locaux par trajet, uniquement sur la facture ou l'annexe).
