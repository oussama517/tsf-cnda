# Cas 23 — support papier 606b

| | |
|---|---|
| Facture | F-2026-011 (société TAXIS CNDA) |
| Pièce déposée | `01_cas_passants/CAS23/papier/CAS23_606b_volet_organisme.pdf` — 1 page, 126 138 octets |
| SHA-256 | afaa64d9c99b2bf517da79bd026b6a771cfc1e19b4f3fa6f43b7025bdae5320c |
| Produite le | 18/09/2026 vers 19:20 (heure de Paris), dans l'application TSF sur le simulateur iOS, depuis la facture réelle, par « Produire le support papier (606b) » |
| Contrôle | empreinte identique à celle du document conservé par le serveur (`invoice_documents`, principal, feuillet 1) |
| Annexe | aucune : un seul trajet |

Relu sur le document rendu : case FX2 cochée et FX1 vide (forfait Grande Ville, 28,00 €,
comme le flux B2 transmis) ; date 01/07/2025 entière ; départ « Hôpital Fictif, 160 Rue
Léon Blum, 69100 Villeurbanne · INSEE 69266 · FINESS 690123456 » en entier ; tarif km
1,22 € ; kilométrique 48,80 € (40 km facturés × 1,22 €) ; total 76,80 €.

Remplace le 606b du 18/09 à 17:54, non conforme, conservé dans `papier_non_conforme/`.
Correction : commit 7ad57d9.

## Écart connu avec le flux transmis

Le flux B2 LOT-2026-011, transmis avant la correction, porte 000000 en prix unitaire du
kilomètre (type 4T, position 63). Il reste la référence et n'est ni modifié ni rejoué. Son
forfait (type 2, 28,00 €) et ses montants sont ceux que le 606b imprime.
