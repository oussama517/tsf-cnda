# Conclusion — que faire après le compte rendu du CNDA (dossier 2350)

Compte rendu du 30/11/2026 · TSF 1.0 (package documentaire 03.00 / tests 03.00.00) · HK INVEST · numéro de facturation 992508762.
Référence de calcul : l'Annexe 30 (fichier du CNDA), qui fait foi.

## 1. En bref

- Le CNDA demande de **soumettre une nouvelle demande de pré-examen**. Il ne faut relivrer **que les tests en erreur (KO) ou manquants**.
- **Ne pas renvoyer les cas OK :**
  - cas passants (8) : 2, 3, 4, 11, 17, 20, 21, 22 ;
  - cas non passant (1) : NP 01.
- Le cas 22 a un flux OK, mais le CR lui renvoie la remarque générale sur le **papier** : son papier est à refaire (son flux reste le lot 171).

## 2. Les erreurs, expliquées simplement

### A) Remarques générales (à appliquer partout)

- **T1, positions 11 à 16** (origine du fichier) : à **blanc**. Les lots 157 à 171 sont déjà conformes ; seuls les anciens lots (136 à 154) ne le sont pas.
- **Facture et annexe papier** (cas 15, 16, 19, 22, 23) :
  - chaque chiffre dans sa case ;
  - les suppléments locaux détaillés **trajet par trajet** ;
  - le détail **une seule fois** : sur la facture, ou sur l'annexe, jamais sur les deux.

### B) Erreurs de calcul sur certains cas

- **T4 — KXN, prix unitaire faux** (cas 9, 13, 14, 15, 16, 18, 19). Les montants qui en découlent (totaux, parts organisme et assuré) le sont aussi.
  - **Cause trouvée :** la majoration nuit / dimanche / jour férié doit s'appliquer au **prix unitaire du km, arrondi au centime**, après le coefficient de retour à vide, puis on multiplie par les km facturables (distance − 4 km). TSF l'appliquait au total.
  - Vérifié sur les valeurs de l'Annexe 30 (cas 4, 8, 9, 11, 13, 14).
- **T4 — TPR, quantité et base fausses** (cas 19 seulement) : le traceur TPR est unique, quantité 01, dénombrement = nombre de trajets (02), prix unitaire et base 0000002 (Annexe 30, « TP CONTRE TP CAS 3 »).
- **Indicateurs par trajet de la bibliothèque de cas** (écarts avec la feuille « LISTE DES CAS ANNEXE 30 », qui changent le KXN et les traceurs) :
  - **cas 19** : retour à vide sur **un seul** trajet (RX1 en quantité 01), pas sur les deux ;
  - **cas 15** : le trajet 3 (4 patients) n'est **pas** « trajet seul » (abattement 37 %, traceur AB4 et non AB0) ;
  - **cas 16** : retour à vide sur les trajets **3 et 5**, pas 4 et 5.
  - Le cas 18 est conforme (retour à vide OUI dans « TP CONTRE TP CAS 2 »).

## 3. Les 16 cas KO à corriger et relivrer

| Groupe | Cas | À refaire |
|---|---|---|
| KO remarques générales seulement (9) | 1, 5, 6, 7, 8, 10, 12, 15 Bis, 23 | Flux (T1 à blanc) ; papier en plus pour le 23 |
| KO T4-KXN + remarques générales (6) | 9, 13, 14, 15, 16, 18 | Flux ; papier en plus pour 15 et 16 |
| KO T4-KXN + T4-TPR + remarques générales (1) | 19 | Flux et papier |
| Papier seulement | 22 | Papier (flux inchangé, lot 171) |

Montants KXN attendus après correction (tarif km Isère 1,22 €), à contrôler sur les flux régénérés :

| Cas | KXN attendu |
|---|---|
| 9 | 332,75 € |
| 13 | 216,29 € |
| 14 | 266,48 € |
| 15 | 467,02 € |
| 16 | 851,91 € |
| 18 | 167,75 € |
| 19 | 279,38 € |

## 4. Ce qu'il faut faire, étape par étape

### Étape 1 — Corriger TSF

- Laisser T1 [11-16] à blanc dans les fichiers B2 (déjà fait dans le générateur).
- Appliquer l'arrondi du prix unitaire KXN (migration `20261130100000`) et le TPR unique du cas 19.
- Aligner la bibliothèque de cas sur l'Annexe 30 pour les cas 15, 16 et 19 (migration `20261201100000`).
- Papier : chiffres dans les cases, suppléments détaillés par trajet, détail sur la facture **ou** l'annexe (corrections Swift, à compiler et vérifier à l'écran). Le n° de facture du papier s'imprime en 9 chiffres, comme dans le flux B2 (`002026167`).

### Étape 2 — Régénérer et transmettre uniquement les cas KO

- Appliquer les migrations sur le projet, puis régénérer les 16 cas (`cnda_preparer_cas.sh`), **un lot et un fichier par cas**.
- **Chaque lot doit avoir un numéro jamais utilisé** (supérieur à 171) : le frontal conserve les lots 160 jours.
- Un lot ne doit pas avoir été **créé plus de 90 jours avant son envoi**.
- Transmettre en mode TEST au frontal du CNDA (`01348@348.01.rss.fr`).
- **Attendre le RSP de paiement de chaque flux** (48 h ouvrées après l'envoi) avant de déposer. En cas de RSP de rejet, corriger la facture.
- Compléter le plan de tests Rev6 (N° Facturation, N° Facture, N° Lot, ID fichier B2 T0 [50-55], date d'envoi) : script `completer_plan_30-11.py`.

### Étape 3 — Papiers et dépôt

- Générer depuis l'app les papiers des cas **15, 16, 19, 22 et 23** à partir des flux régénérés, et les contrôler à l'écran.
- Assembler le paquet avec `assembler_redepot_30-11.py` (contrôle des flux et des papiers, SHA-256).
- Déposer la nouvelle demande de pré-examen sur le portail du CNDA (le plan de tests indique `https://sicnda.ameli.fr`, le volet technique `https://cnda.ameli.fr` : **confirmer l'adresse**), avec uniquement les tests corrigés. Le dépôt doit avoir lieu dans les **160 jours** de conservation des lots.

## 5. Points encore ouverts

- Papier du cas 16 : « dispense d'avance des frais » (totale ou partielle).
- Cas 15, lignes TMR : le flux compte 3 trajets TPMR, le cahier n'en cite que 2 (le CR ne le signale pas).
- Le renvoi aux « remarques générales » figure aussi sur des cas dont le T1 est déjà à blanc : à traiter comme une mention standard, sauf réponse contraire du CNDA.
