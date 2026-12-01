# Paquet CNDA « Facturation B2 Nouvelle Convention Taxis » — écarts et améliorations

Analyse du paquet officiel fourni le 2026-08-29, confronté au schéma et au code
réellement écrits. Établie par lecture des trois documents, pas par déduction.

## Ce que contient le paquet

| Document | Version | Ce qu'il apporte |
|---|---|---|
| `Facture_Taxi_et_annexe_606b_092025.pdf` | 09/2025 | Le formulaire officiel, page principale et annexe |
| `VOL_TECH_TA-rev2.pdf` | rev 2, 20/11/2025 | Processus de tests à distance CNDA, contraintes des flux B2 |
| `Cahier de Test_Facturation B2 NC TAXIS v03.00.00.pdf` | 03.00.00, 12/02/2026 | 24 cas passants, 3 cas non passants, test technique, **règles de traçabilité** |

Le fond officiel statique est versionné dans le dépôt :
`TSF/Resources/Forms/606b-09-2025.pdf`, empreinte SHA-256
`b14dd5ca1afb85c32fabbdfdc8b76c06ba3946f67e12e2c18fdae906710c2ad7`.
Un modèle AcroForm canonique a ensuite été fourni pour l'intégration, empreinte
`81ca9ad768cab7e89397511a60127aada684404caebfa44933b32cb40153f916`.
Il doit remplacer la ressource statique après contrôle visuel et logique. Voir
`SOURCE_REFERENCES.md` et `ACROFORM_FIELD_MAP.md`.

## Le blocage du moteur de rendu est levé

Trois faits mesurés sur le fichier, dont le moteur aura besoin :

- **page 1 : A4 portrait**, 595,276 × 841,89 pt, rotation 0° ;
- **page 2 : A4 PAYSAGE**, 841,89 × 595,276 pt, rotation 0°. L'annexe n'a pas la
  même orientation que la page principale — un moteur qui poserait les deux sur
  le même repère se tromperait sur toute l'annexe ;
- le fond versionné ne contient aucun champ ; le nouveau modèle d'intégration
  contient 278 champs AcroForm, 278 widgets et une apparence `/AP /N` par
  widget. Le chemin nominal devient remplissage, vérification puis
  aplatissement, sans placement par coordonnées.

## Ce que le formulaire confirme, et qui était supposé

Trois hypothèses posées sans le document se vérifient :

- **2 trajets sur la page principale** (une ligne Aller, une ligne Retour) et
  **10 trajets par feuillet d'annexe** (lignes numérotées 1 à 10). La colonne
  générée `invoices.annex_sheet_count` calcule exactement cela.
- **Le numéro d'immatriculation occupe 13 cases, puis un espacement plus large,
  puis 2 cases pour la clé.** Accepter les deux longueurs et ne vérifier la clé
  que si elle est fournie correspond au formulaire.
- **Les cinq lignes de tarification** sont bien FX1/FX2, KXN, SX1, PEA, TMR, et
  les trois colonnes sont « Dépense Réelle (DR) = Base de remboursement (BR) »,
  « Part organisme obligatoire (= BR × Taux) » et « Part assuré(e) (= BR − Part
  organisme) ». La contrainte `base_cents = organisme_cents + insured_cents` est
  littéralement la seconde identité imprimée sur le formulaire.

## L'écart le plus grave : la traçabilité du barème

Le cahier de test consacre une section entière — « Sécurisation des données de
facturation », § 2.7 — aux **règles de traçabilité des mises à jour de données**.
Elle impose :

> Historisation : historique sur 27 mois · **impossibilité de modifier les
> données historisées**

`company_tariffs` est versionné par date d'effet, ce qui satisfait
l'historisation. Mais ses policies autorisent `UPDATE` et `DELETE` à un
administrateur : **une ligne historisée est modifiable, ce que la conformité
interdit**. C'est le même raisonnement que pour les factures validées, appliqué
au barème, et il n'a pas été fait.

### Le barème n'a pas le bon axe de portée

Le mémento du cahier de test montre **trois portées distinctes**, et ma table
n'en connaît qu'une, la société :

| Donnée | Portée réelle | Exemple du mémento |
|---|---|---|
| Tarif kilométrique de base | **Département d'ADS** | « Cf. dernière Convention » |
| Seuil kilométrique de trajet seul | **Organisme local d'AM de l'ADS** | 261 → 30 km · 381 → **33 km** · 691 → 35 km |
| Suppléments forfaitaires n° 01, 02, 03 | **Organisme local d'AM de l'ADS** | 381 → 7,11 € / 9,11 € / 11,11 € |
| Type et tarif de forfait, distance minimale, coefficients à vide, majoration nuit/férié, % abattement, tarif TMPR | **National** | § 2.4.1 |

Deux conséquences concrètes :

- le seuil « trajet seul » vaut **33 km** pour la CPAM de l'Isère, pas 30. Le
  formulaire le disait déjà en note : « le seuil de 30 km constitue un minima,
  une valeur supérieure peut avoir été négociée localement ». Un seuil écrit en
  dur produirait des factures fausses hors de la zone où il a été codé ;
- un barème rattaché à une société ne peut pas exprimer une valeur nationale ni
  une valeur de caisse. Deux sociétés de la même caisse dupliqueraient la même
  ligne, et divergeraient à la première mise à jour.

### Le supplément forfaitaire est un code, pas un montant

`transport_jobs.local_supplement_cents` stocke un montant libre. Le cahier de
test attend un **numéro de supplément forfaitaire — 01, 02 ou 03 — ou « N »**,
dont le montant se déduit de la caisse de rattachement de l'ADS. Saisir le
montant à la main, c'est autoriser une valeur qui ne figure dans aucun barème.

## Deux règles que les cas non passants imposent

Les cas « non passants » décrivent ce que le logiciel doit **refuser**. Deux
d'entre eux se lisent sans ambiguïté et sont directement encodables :

| Cas | Situation | Règle qui en découle |
|---|---|---|
| NP 02 | Refus du transport partagé **et** tiers payant AMO | Refuser le transport partagé implique de payer directement le transporteur **sans dispense d'avance de frais** — c'est le texte même du formulaire. Donc `shared_transport_refused` ⟹ `advance_waiver = 'aucune'` et `direct_payment = true`. |
| NP 03 | Refus du transport partagé **et** 2 malades transportés | On ne peut pas refuser le transport partagé et transporter deux patients. Donc `shared_transport_refused` ⟹ `passenger_count = 1`. |

Le cas NP 01 enchaîne deux trajets du même jour dont le second ne part pas
d'où le premier est arrivé — départ Bourgoin-Jallieu → arrivée Valence, puis
départ Grenoble. **Lecture personnelle, à confirmer** : le contrôle visé est la
cohérence de chaînage d'un aller-retour. Le document ne nomme pas le contrôle
attendu pour chaque cas non passant, il demande à l'éditeur d'expliquer les
siens.

## Champs manquants, constatés dans les documents

| Manque | Source | Ajout |
|---|---|---|
| Adresse postale du bénéficiaire | Cahier de test v02.01.00, « ajout coordonnées bénéficiaires (nom, prénom, adresse postale) » | `patients.address`, `patients.postal_code` |
| Code commune, département et caisse de l'ADS | Mémento, colonnes « code commune d'ADS », « département d'ADS », « code caisse » | `vehicles.ads_insee`, `ads_department`, `ads_local_organisme` |
| N° de supplément forfaitaire | Tous les cas de test | `transport_jobs.local_supplement_code` |
| Détail des suppléments locaux | Formulaire, pages 1 et 2 | `invoices.local_supplement_detail` |
| Numéro d'agrément CNDA | Volet technique § 1.2.4, type 6 position 61-72 | `companies.b2_agreement_number` |
| Distinction test / production des flux | Volet technique § 1.2.4 | `companies.b2_test_mode` |
| Référence NOEMIE 531 ou 900 | Volet technique § 1.3 | `noemie_returns.reference` |
| Rang de naissance | Consignes : « le rang de naissance est valorisé à 1 » | `patients.birth_rank` |

## Contraintes d'exploitation des flux B2

Le volet technique pose des règles que le moteur de télétransmission ignore :

- **un lot dont la date de création précède de plus de 90 jours sa transmission
  est refusé** par le serveur Frontal. Rien ne l'empêche aujourd'hui ;
- le serveur archive les lots sur **160 jours**, pendant lesquels le numéro de
  lot doit changer à chaque transmission. La numérotation
  `LOT-AAAA-NNN` par société ne réutilise jamais un numéro : conforme, mais ce
  n'était pas une intention explicite ;
- les retours se répartissent en **messages de service** (rejet global du
  fichier) et **RSP NOEMIE 531 — paiements — ou 900 — rejets et signalements**.
  L'énumération `noemie_status` ne distingue pas les deux références ;
- les flux partent en SMTP sur le Réseau SESAM-Vitale, chiffrement de transport,
  vers `01348@348.01.rss.fr` en test. Hors périmètre de l'application iOS : cela
  relève d'un connecteur serveur, et le bouton « Télétransmettre » reste simulé.

## Ce que le cahier de test offre gratuitement

24 cas de facturation passants et 3 non passants, chacun avec son contexte
complet — NIR, trajets, distances, horaires, véhicule, ADS, caisse. C'est un
**jeu d'acceptation prêt à l'emploi** pour le moteur de tarification, bien plus
représentatif que des données inventées. Les identités y sont fictives et
publiées par le CNDA (« HOPITAL CNDA », « GENE Alain », « MARTIN Jean ») : les
reprendre ne heurte pas l'interdiction de recopier les données de la vidéo.

## Ordre de travail proposé

1. **Immuabilité du barème historisé** — exigence de conformité, et le correctif
   est du même ordre que celui déjà écrit pour les factures validées.
2. **Champs manquants et règles des cas non passants** — additif, sans décision
   de conception.
3. **Portée du barème sur trois axes** — national, caisse, département. C'est une
   refonte de `company_tariffs` : elle mérite d'être validée avant d'être écrite.
4. **Moteur de rendu 606b** — désormais possible, le fond étant versionné.
5. **Reprise des 24 cas du cahier de test** comme jeu d'acceptation du moteur de
   tarification.
