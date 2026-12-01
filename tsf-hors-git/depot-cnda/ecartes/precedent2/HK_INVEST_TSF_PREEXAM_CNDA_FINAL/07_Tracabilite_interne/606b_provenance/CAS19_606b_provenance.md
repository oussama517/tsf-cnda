# Cas 19 — support papier 606b

| | |
|---|---|
| Facture | F-2026-009 (société TAXIS CNDA) |
| Pièce déposée | `01_cas_passants/CAS19/papier/CAS19_606b_volet_organisme.pdf` — 1 page, 126 454 octets |
| SHA-256 | 3f70e153648424803d81fddb94ddcb4e891e7a5d6db8d8081cc6142545a72773 |
| Produite le | 18/09/2026 vers 19:19 (heure de Paris), dans l'application TSF sur le simulateur iOS, depuis la facture réelle, par « Produire le support papier (606b) » |
| Contrôle | empreinte identique à celle du document conservé par le serveur (`invoice_documents`, principal, feuillet 1) |
| Annexe | aucune : deux trajets, qui tiennent sur la page principale |

Relu sur le document rendu : dates 01/07/2025 et 14/07/2025 entières ; majoration N
(aller, 20h00) et F (retour, 14 juillet) ; tarif km 1,22 € sur les deux trajets ;
supplément 02, péage 7,10 €, TPMR oui, retour à vide oui.

Remplace le 606b du 18/09 à 17:43, non conforme, conservé dans `papier_non_conforme/`.
Correction : commit 7ad57d9 (tarif km, majoration et forfait lus dans le moteur ; corps
réduit au lieu de couper le texte).

## Écart connu avec le flux transmis

Le flux B2 LOT-2026-009, transmis avant la correction, porte 000000 en prix unitaire du
kilomètre (type 4T, position 63). Il reste la référence et n'est ni modifié ni rejoué. Le
montant kilométrique transmis, lui, est juste : il est calculé au barème de l'Isère
(1,22 €/km), que le 606b imprime désormais.
