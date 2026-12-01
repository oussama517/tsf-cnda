# Cas 16 — support papier 606b

| | |
|---|---|
| Facture | F-2026-025 (société TAXIS CNDA) |
| Pièce déposée | `01_cas_passants/CAS16/papier/CAS16_606b_volet_organisme.pdf` — 2 pages, 236400 octets |
| SHA-256 | 75a827aab08399de506b4d7a32d27df037b0d3ed8ffcdc944e87e1b79e1c5c6a |
| Produite le | 18/09/2026, dans l'application TSF sur le simulateur iOS, depuis la facture réelle, par « Produire le support papier (606b) » |
| Contrôle | empreinte identique à celle du document conservé par le serveur (`invoice_documents`, principal, feuillet 1) |
| Contenu | cinq trajets : page principale (trajets 1 et 2) et annexe (trajets 3 à 5) |

Relu sur le document rendu : majorations —, F, F, —, N ; abattements 5 %, 23 %, 23 %, 5 %, — ; suppléments « 01 - 03 » à partir du trajet 2 ; tarif km 1,22 € ; nature d'assurance maternité.

Produit après les corrections du générateur 606b (commits 7ad57d9 et 80ab00c) : tarif
kilométrique, majoration, forfait, taux d'abattement et suppléments lus dans le moteur ;
corps réduit au lieu de couper le texte.
