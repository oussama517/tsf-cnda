# Plan de lots témoins — sortie du motif 0601 (mis à jour avec l'Annexe 30)

État : 19 lots rejetés 0601 (097-112, 114-116 ; 117-135). Cas 16 payé (lot 113), cas 17-20 HTP validés.

## Cause établie (Annexe 30, CNAM 26/09/2025, feuilles « CONVENTION CAS n »)
Nature d'assurance 10, justificatif 0, TP AMO seul (dest. 05) : **taux 055**, pas 065 ni 100.

| Ligne | Base (96-102) | Taux (103-105) | AMO (106-112) | Honoraires (113-119) |
|---|---|---|---|---|
| FX1 (cas 1) | 0001300 | **055** | 0000715 | 0001300 |
| KXN, SX1, PEA, TMR (cas 5, 6, 7, 10) | = dépense | **055** sur toutes | 55 % de la base | = base |
| Traceurs (AB0, AB2, NXN…) | 0000002/4 | 000 | 0 | 0, qualificatif G |

Maternité / RLAM (nature 30, 13) : taux 100 (cohérent avec le lot 113 payé).

**C2S, TP AMO & AMC (dest. 15) — cas 19 de l'Annexe 30, différent de nos lots :**
- lignes tarifantes : base 0000000, **taux 000**, AMO 0000000, honoraires = montant, **qualificatif `N` (position 120)**, **part AMC (122-128) = montant total** ;
- type 2 : positions 119-128 = numéro d'organisme complémentaire (exemple `0075500017`), justificatif d'exonération 0, nature 10 ;
- type 5 : total remboursable AMO 0, total AMC = total facture.

## Écarts à corriger avant tout envoi
1. Cas 01-14, 15 Bis (hors C2S), 23 : taux 065 / 100 → **055** sur FX1/FX2, KXN, SX1, PEA, TMR ; AMO = ARRONDI(base × 0,55 ; 2) ; type 5 recalculé. Traceurs inchangés.
2. Cas C2S (15, 15 Bis, 21, 22 selon le cahier) : passer au schéma AMC ci-dessus (taux 000, AMO 0, qualificatif N, AMC = montant, numéro OC en type 2).
3. Vérifier le fichier réellement parti pour LOT-2026-097 (065 ou 650 ?) et mettre à jour `SUIVI.md` (RSP du 13/11).
4. Envoyer `question_support_taux_0601.txt` (version mise à jour : demande de confirmation, pas de question ouverte).

## Lots témoins (un lot = une facture ; nouveaux numéros de lot ; avant 7h00 ; RSP à J+2)
| Lot témoin | Cas | Contenu |
|---|---|---|
| T1 | 01 | maladie standard, taux 055 |
| T2 | 15 | C2S, schéma AMC de l'Annexe 30 (numéro OC à confirmer par le CNDA) |
| T3 | 05 | supplément SX1 + ADS 38053 (question 4) |

Lecture : 531 = valide ; 0601 = écart restant (comparer à l'Annexe 30 ligne par ligne) ; autre motif = couche suivante.

## Puis, par familles (un RSP lu entre chaque paquet)
- Péage / TPMR / majoration : cas 08 (et 06, 07, 09)
- Transport partagé, abattements : cas 10 (puis 11-14)
- Grande ville FX2 : cas 23
- Reste : 02-04, 12-14, 15 Bis, 21, 22

Ne pas renvoyer le cas 16 (payé) ni 17-20 (HTP, confirmé CNDA le 23/10).
