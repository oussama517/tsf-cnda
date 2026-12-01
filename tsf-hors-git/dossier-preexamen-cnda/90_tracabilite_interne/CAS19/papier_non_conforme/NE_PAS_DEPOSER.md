606b produit le 18/09/2026 depuis la facture réelle F-2026-009 — NON CONFORME, ne pas déposer :
- date des trajets tronquée (« 14/07/202 ») ;
- colonne « Majoration N ou F » vide alors que le trajet 1 est de nuit (20h00) et le trajet 2 un jour férié (14/07) ;
- colonne « Tarif km » vide.
Cause : le 606b lit la majoration et le tarif km dans des colonnes du trajet que le parcours CNDA ne renseigne pas (ils sont calculés par le moteur de tarification), et le texte trop long est coupé au lieu d'être réduit. À reproduire après correction.
