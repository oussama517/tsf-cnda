# Dossier de pré-examen CNDA — TSF 1.0, HK INVEST

Convention Taxis, package Facturation B2 v03.00.00. Numéro AM / facturation 992508762 (attribué par le CNDA en remplacement de 992521013).

Dépôt depuis l'espace personnel du CNDA (https://cnda.ameli.fr). **Rien n'y est déposé sans accord explicite. Aucun flux n'est envoyé depuis ce dossier.**

## Ce que le CNDA exige (volet technique rev2, § 2.3)

1. **Les preuves de tests demandées pour chaque cas** : dossiers `01` à `04`.
2. **Le plan de tests personnalisé, complété** : `00_plan_de_tests/`.

## Organisation

| Dossier | Contenu | Se dépose |
|---|---|---|
| `00_plan_de_tests/original/` | Le plan Rev6 tel que reçu, en lecture seule, avec son empreinte (`SHA256.txt`) | non |
| `00_plan_de_tests/… (copie de travail).xlsx` | La copie complétée au fur et à mesure | oui |
| `01_cas_passants/CASxx/` | `b2/` (fichier tel que transmis) ; `papier/` pour les cas 15, 16, 19, 22 et 23 ; `PIECES.md` | oui |
| `02_cas_non_passants/NPxx/` | `explication.md`, `captures/`, `PREUVES_ATTENDUES.md` | oui |
| `03_test_technique/TECH1/` | `explication.md`, `flux/`, `retour/`, `captures/`, `PREUVES_ATTENDUES.md` | oui |
| `04_securisation_donnees/` | `explication.md`, `captures/`, `PREUVES_ATTENDUES.md` | oui |
| `90_tracabilite_interne/` | Journal des envois, preuve SMTP du relais, fiches, versions lisibles, captures de préparation | **non** |

Les fichiers `PIECES.md` et `PREUVES_ATTENDUES.md` décrivent les emplacements réservés. Ils ne contiennent aucune pièce.

## Suivi

L'état de chaque cas, le lot de référence et le compteur des RSP se lisent dans **`SUIVI.md`** (seule source de suivi).

- **20 cas en tiers payant** (01–16, 15 Bis, 21–23) : lots de référence LOT-2026-077 → 096, transmis le 21/10/2026 ; **20 RSP attendus**.
- **4 cas hors tiers payant** (17–20) : lots de référence LOT-2026-070 → 073, transmis le 17/10/2026 ; **aucun RSP attendu, ne pas retransmettre** (confirmation du CNDA du 23/10/2026, voir `01_cas_passants/CASxx/JUSTIFICATION_HTP.md` et `90_tracabilite_interne/reponses_cnda/`).

## Avant de déposer (volet § 2.1, cahier p. 6)

- [ ] Aucun message de service pendant, pour aucune facture transmise.
- [ ] Un RSP reçu pour chacune des 20 factures en tiers payant (LOT-2026-077 → 096) ; aucun RSP attendu pour les 4 factures HTP (cas 17–20).
- [ ] Une facture = un lot = un fichier ; un numéro de lot neuf à chaque rejeu.
- [ ] Flux encore conservés par le CNDA : 160 jours selon le volet, 90 jours selon le plan. Viser les 90 jours.
- [ ] Copie de travail du plan complétée pour chaque cas envoyé ; original intact (comparer avec `original/SHA256.txt`).
- [ ] En cas de RSP de rejet : corriger la facture pour qu'elle corresponde au résultat attendu (plan, « Mode opératoire »).

## Paquet de dépôt

```bash
cd ~/Developer/tsf && python3 supabase/scripts/cnda_depot.py
```

Contrôle complet du dossier contre la base (lecture seule), puis construction dans `~/Developer/tsf-hors-git/depot-cnda/` :

- tant qu'un RSP 531 manque, ou qu'un 900 / retour inattendu / retour non rattaché est en suspens :
  `HK_INVEST_TSF_PREEXAM_CNDA_EN_ATTENTE_RSP(.zip)`, avec `05_RSP_EN_ATTENTE/README_RSP_EN_ATTENTE.txt` ;
- sinon : `HK_INVEST_TSF_PREEXAM_CNDA_FINAL(.zip)`, RSP bruts dans `05_RSP_recus/`.

Aucun RSP n'est simulé. Le script ne dépose rien.

## Verser un cas envoyé

```bash
cd ~/Developer/tsf && ./supabase/scripts/cnda_dossier_cas.sh --projet awfgqrphrfzrsyisfpam --cas 01 --lot LOT-2026-001 --societe "TAXIS CNDA" --email oulalite.oussama.24@ump.ac.ma
```

Le script écrit le fichier B2 **tel qu'il est parti** (enregistrements de 128 octets bout à bout) dans `b2/`, après avoir vérifié l'empreinte stockée en base. Il écrit aussi la fiche interne du cas. Il n'envoie rien et n'écrit rien en base.

## Règles de la campagne

- Captures : uniquement depuis le simulateur iOS intégré, avec le vrai scénario joué sur le vrai backend. Aucune maquette.
- Aucun envoi sans accord explicite après aperçu. LOT-2026-001 ne se renvoie pas.
