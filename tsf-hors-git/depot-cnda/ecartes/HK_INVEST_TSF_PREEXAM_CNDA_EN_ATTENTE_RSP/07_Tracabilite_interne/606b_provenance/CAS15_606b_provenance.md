# Cas 15 — support papier 606b

| | |
|---|---|
| Facture | F-2026-023 (société TAXIS CNDA) |
| Pièce déposée | `01_cas_passants/CAS15/papier/CAS15_606b_volet_organisme.pdf` — 2 pages, 235621 octets |
| SHA-256 | fabdb26e1e4fec07fd37e06bbdb84b6032e36a10470e6db5f19bfd53bb07143b |
| Produite le | 18/09/2026, dans l'application TSF sur le simulateur iOS, depuis la facture réelle, par « Produire le support papier (606b) » |
| Contrôle | empreinte identique à celle du document conservé par le serveur (`invoice_documents`, principal, feuillet 1) |
| Contenu | trois trajets : page principale (trajets 1 et 2) et annexe (trajet 3) |

Relu sur le document rendu : trajet 1 : 01/07/2025, sans majoration ; trajet 2 : 01/07/2025 20h00, N, 3 malades, 35 % ; trajet 3 : 14/07/2025, F, 4 malades, trajet seul au-delà du seuil, 5 % ; tarif km 1,22 € ; supplément 01 ; C2S en tiers payant AMO et AMC.

Produit après les corrections du générateur 606b (commits 7ad57d9 et 80ab00c) : tarif
kilométrique, majoration, forfait, taux d'abattement et suppléments lus dans le moteur ;
corps réduit au lieu de couper le texte.
