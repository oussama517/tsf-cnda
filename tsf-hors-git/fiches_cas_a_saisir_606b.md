# Cas 15, 16, 19, 23 : fiches pour recréer les factures dans l'app (attestation et signature avant validation)

Pourquoi : une facture validée est immuable (`invoice_frozen`) : l'attestation de l'assuré et la signature du transporteur
ne s'enregistrent qu'AVANT la validation. Les factures F-2026-201, 203, 205 et 206 sont déjà validées et envoyées ; pour
avoir des papiers complets, il faut recréer ces 4 cas, puis renvoyer leurs flux (nouveaux lots) et produire leurs papiers.
Le cas 22 (F-2026-174) n'est PAS à recréer : son flux est inchangé et son attestation existe déjà.

Source des données : bibliothèque de cas TSF (celle qui a produit les flux envoyés), migrations appliquées.

## Procédure (identique pour les 4 cas)

1. Module de télétransmission → **Cas de test** → le cas → **Préremplir la saisie** (crée un BROUILLON avec tous les trajets
   ci-dessous : ne pas les ressaisir). Le mode « examen de conformité » doit être désactivé.
2. **Préparation CNDA** → toucher la NOUVELLE facture.
3. **Attester** chaque trajet : lieu, date du trajet, « Impossibilité de signer » activée (+ refus du partage si indiqué).
4. **Attestation de l'assuré** : lieu, date du premier trajet, « Impossibilité de signer » activée.
5. **Signature du transporteur** : dessiner une signature, valider.
6. **Appliquer la tarification**.
7. **Valider la facture** (les contrôles doivent être verts).
8. **Mettre en lot**, puis **Produire le fichier**.
9. **Produire le support papier (606b)**.
10. Envoyer le lot avec `cnda_envoi.sh` (empreinte « base » de l'export), puis attendre le RSP.

L'ordre est impératif : attestation et signature (3 à 5) AVANT la validation (7).

## Cas 15 : 3 trajets, C2S (TP AMO et AMC)

- Bénéficiaire : ONZE (HOPITAL CNDA), NIR 2 75 12 26 220 075 01, né le 21/12/1975. Nature d'assurance 10, taux 55, C2S.
- Véhicule AD-002-FG (ADS 380531, Bourgoin-Jallieu, caisse 381), conducteur MARTIN Jean.
- Attestation : lieu « Bourgoin-Jallieu » ; dates 01/07/2025, 01/07/2025, 14/07/2025 ; refus du partage : non.

| N° | Date | Horaire | Départ | Arrivée | Km | Patients | TPMR | Vide | Supp. | Péage |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 01/07/2025 | 10h00-11h51 | Rue de la Gare, 38300 Bourgoin-Jallieu (38053) | CH de Valence, 179 Bd Maréchal Juin, 26000 Valence (26362) | 97 | 1 | oui | non | 01 | – |
| 2 | 01/07/2025 | 20h00-21h21 | CH de Valence (26362) | Bourgoin-Jallieu (38053) | 125 | 3 | oui | non | 01 | 5,07 € |
| 3 | 14/07/2025 | 10h00-11h21 | Bourgoin-Jallieu (38053) | CH de Valence (26362) | 125 | 4 | oui | OUI | 01 | 3,80 € |

Trajet seul : non pour les 3 trajets. Résultat attendu : KXN 467,02 € ; traceurs NXN, NXF, AB3, AB4, RX1 (pas d'AB0).

## Cas 16 : 5 trajets, maternité (taux 100)

- Bénéficiaire : DEUX (HOPITAL CNDA), NIR 2 74 03 26 220 056 22, né le 15/03/1974. Nature 30 (maternité, DPG 01/02/2025), TP AMO seul.
- Véhicule AD-001-EF (ADS 381851, Grenoble, caisse 381), conducteur MARTIN Jean.
- Attestation : lieu « Grenoble » ; dates = celles de chaque trajet ; refus du partage : non.
- Lyon = Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon (69123) ; Grenoble = 3 Rue de la Liberté, 38000 Grenoble (38185).

| N° | Date | Horaire | Trajet | Km | Patients | Seul ≥ seuil | Vide | Supp. | Péage |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 01/07/2025 | 10h00-11h16 | Grenoble → Lyon | 106 | 2 | OUI | non | – | 6,80 € |
| 2 | 14/07/2025 | 10h00-11h16 | Lyon → Grenoble | 106 | 2 | non | non | 01 + 03 | 6,80 € |
| 3 | 14/07/2025 | 17h00-18h16 | Grenoble → Lyon | 106 | 2 | non | OUI | 01 + 03 | 6,80 € |
| 4 | 15/07/2025 | 10h00-11h16 | Lyon → Grenoble | 106 | 4 | OUI | non | 01 + 03 | 3,40 € |
| 5 | 15/07/2025 | 20h00-21h51 | Grenoble → Lyon | 97 | 1 | non | OUI | 01 + 03 | – |

TPMR : non. Forfait FX2 (Grenoble et Lyon). Résultat attendu : KXN 851,91 € ; traceurs NXN 1, NXF 2, AB0 2, AB2 2, RX1 2.

## Cas 19 : 2 trajets, hors tiers payant (HTP), refus du transport partagé

- Bénéficiaire : CINQUANTB (HOPITAL CNDA), NIR 1 79 02 63 220 417 03, né le 01/02/1979. Nature 10, HTP, taux 55.
- Véhicule AD-001-EF (ADS 381851, Grenoble), conducteur MARTIN Jean.
- Attestation : lieu « Bourgoin-Jallieu » ; dates 01/07/2025 et 14/07/2025 ; **refus du transport partagé : OUI sur le trajet 2**.

| N° | Date | Horaire | Départ | Arrivée | Km | Patients | TPMR | Vide | Supp. | Péage |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 01/07/2025 | 20h00-20h45 | 3 Rue de la Liberté, 38000 Grenoble (38185) | Rue de la Gare, 38300 Bourgoin-Jallieu (38053) | 65 | 1 | oui | OUI | 02 | 7,10 € |
| 2 | 14/07/2025 | 10h00-10h45 | Grenoble (38185) | Bourgoin-Jallieu (38053) | 65 | 1 | oui | non | 02 | 7,10 € |

Résultat attendu : KXN 279,38 € ; RX1 en quantité 01 ; TPR : quantité 01, dénombrement 02, base 0000002 ; TMR 2.
Pas d'annexe (2 trajets) : le détail des suppléments figure sur la page 1.

## Cas 23 : 1 trajet, forfait Grande Ville

- Bénéficiaire : CINQUANTB (HOPITAL CNDA), NIR 1 79 02 63 220 417 03. Nature 10, TP AMO seul, taux 55.
- Véhicule AD-001-EF (ADS 381851, Grenoble), conducteur MARTIN Jean.
- Attestation : lieu « Bourgoin-Jallieu » ; date 01/07/2025 ; refus du partage : non.

| N° | Date | Horaire | Départ | Arrivée | Km | Patients | TPMR | Vide | Supp. | Péage |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 01/07/2025 | 10h00-10h40 | Hôpital Fictif, 160 Rue Léon Blum, 69100 Villeurbanne (INSEE 69266, FINESS 690123456) | Rue de la Gare, 38300 Bourgoin-Jallieu (38053) | 44 | 1 | non | non | – | – |

Forfait FX2 (établissement éligible). Résultat attendu : KXN 48,80 € ; total 76,80 €.

## Signature de l'entreprise (tous les cas)

« Fait à » : Grenoble (société TAXIS CNDA, 3 place de la gare, 38000 Grenoble) ; la date est celle du jour de signature.

## Remarques

- Ce sont de NOUVELLES factures : nouveaux numéros F-2026-207 et suivants, nouveaux lots (205 et suivants). Les flux des lots 198,
  200, 202 et 203 (cas 15, 16, 19 et 23) sont alors remplacés ; le plan de tests doit porter les nouveaux lots.
- Le cas 15 de la bibliothèque part de Bourgoin-Jallieu pour le trajet 1 ; le cahier écrit CH Valence → Bourgoin-Jallieu. Le flux
  déjà accepté (RSP 531) a suivi la bibliothèque : ne pas modifier le sens à la main, utiliser « Préremplir ».
