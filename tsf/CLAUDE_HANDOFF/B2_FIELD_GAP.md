# Champs manquants pour la facture 606b-09/2025

Confrontation zone par zone du formulaire officiel au schéma réellement en base
au 2026-08-29, colonnes relevées dans `information_schema`, pas dans la
documentation.

> **État au 2026-08-29, après la tranche « schéma B2 ».** Tout ce qui suit est
> désormais **en base** : neuf tables créées, les colonnes réglementaires
> ajoutées aux cinq tables existantes, RLS et tests compris. Le document est
> conservé tel quel comme trace de l'analyse ; la section finale « Ce qui a été
> réellement écrit » recense les écarts entre ce qui était prévu ici et ce qui a
> été implémenté. Reste ouvert : le moteur de rendu PDF. Un nouveau modèle
> AcroForm canonique est disponible, mais le fichier statique embarqué doit
> encore être remplacé et le mapping de `ACROFORM_FIELD_MAP.md` implémenté.

**Constat d'ensemble** : le schéma actuel couvre environ un cinquième du
formulaire. Il a été conçu pour un tableau de bord et une facturation
simplifiée, pas pour un document réglementaire. Tout ce qui suit s'ajoute par
migrations **additives** : aucune table, aucune colonne, aucune donnée existante
n'est supprimée.

## Schéma actuel, pour mémoire

```
companies            id, name, siret, address, postal_code, city, timezone, created_at, updated_at
patients             id, company_id, first_name, last_name, phone, city, record_status, …
prescriptions        id, company_id, patient_id, transport_job_id, number, issued_on, valid_until, is_complete, …
transport_jobs       id, company_id, patient_id, shared_group_id, transport_type, status,
                     origin_address, destination_address, scheduled_at, notes, …
invoices             id, company_id, number, kind, status, title, amount_cents, transport_job_id, issued_on, …
transmission_batches id, company_id, number, status, prepared_at, sent_at, …
noemie_returns       id, company_id, number, status, batch_id, invoice_id, received_on, label, …
```

## Zone « Entreprise de taxi » — page 1, bas

Données fixes de la société, à ne jamais ressaisir par facture.

| Champ 606b | Existant | À ajouter |
|---|---|---|
| Raison sociale, adresse | `companies.name`, `address`, `postal_code`, `city` | — |
| Identifiant (n° AM) | — | `companies.am_number` |
| Paramètres B2 / SEFi | — | `companies.b2_settings jsonb` |
| Ville de signature par défaut | — | `companies.signature_city` |
| Cachet et signature | — | `companies.stamp_asset_id`, `signature_asset_id` |
| Règles tarifaires conventionnelles | — | table `company_tariffs` |

> Le conducteur, l'immatriculation et le n° ADS **ne sont pas** des données
> société : `MANDATORY_B2_INVOICE.md` les rattache explicitement au transport,
> car ils changent d'un trajet à l'autre.

## Zone « Personne bénéficiaire du transport »

| Champ 606b | Existant | À ajouter |
|---|---|---|
| Nom, prénom | `patients.first_name`, `last_name` | — |
| Nom de naissance | — | `patients.birth_name` |
| Numéro d'immatriculation (NIR) | — | `patients.nir` |
| Date de naissance | — | `patients.birth_date` |
| Centre de paiement / section mutualiste | — | `patients.payment_center`, `mutual_section` |

## Zone « Assuré(e) » — **entièrement absente**

À remplir quand le bénéficiaire n'est pas l'assuré. Rien n'existe aujourd'hui.

| Champ 606b | À ajouter |
|---|---|
| Nom, prénom, nom de naissance de l'assuré | table `insureds` |
| Numéro d'immatriculation de l'assuré | `insureds.nir` |
| Lien bénéficiaire → assuré | `patients.insured_id` nullable |
| Accident causé par un tiers (oui/non) | `patients.third_party_accident boolean` |
| Date de l'accident | `patients.third_party_accident_on date` |

## Zone « Identification du prescripteur et de sa structure »

| Champ 606b | Existant | À ajouter |
|---|---|---|
| Nom, prénom du prescripteur | — | table `prescribers` |
| N° AM | — | `prescribers.am_number` |
| N° RPPS | — | `prescribers.rpps` |
| Raison sociale de la structure | — | `prescribers.structure_name` |
| Identifiant structure (AM, FINESS ou SIRET) | — | `prescribers.structure_identifier` + type |
| N° de prescription en ligne | — | `prescriptions.online_number` |
| Caisse, mutuelle, exonération | — | `prescriptions.fund`, `mutual`, `exemption_code` |
| Taux de prise en charge | — | `prescriptions.coverage_rate` |
| Retour PEC+ | — | `prescriptions.pec_payload jsonb` |
| Lien prescription → prescripteur | — | `prescriptions.prescriber_id` |

## Zone « Transport effectué » — la plus incomplète

Le formulaire attend une ligne par trajet, aller et retour, avec dix-sept
attributs. Le schéma en couvre trois.

| Champ 606b | Existant | À ajouter |
|---|---|---|
| Date, heure de départ | `scheduled_at` (un seul horodatage) | `departure_at` |
| Heure d'arrivée | — | `arrival_at` |
| Adresses départ / arrivée | `origin_address`, `destination_address` | — |
| Code INSEE départ / arrivée | — | `origin_insee`, `destination_insee` |
| FINESS géographique départ / arrivée | — | `origin_finess`, `destination_finess` |
| Sens aller / retour | — | `direction` (enum `aller`, `retour`) |
| Majoration N ou F | — | `surcharge_kind` |
| Nombre de patients | — | `passenger_count` |
| Trajet seul ≥ 30 km | — | `is_solo_long_distance boolean` |
| % abattement transport partagé | — | `shared_discount_percent` |
| Distance parcourue | — | `distance_km numeric` |
| Conducteur | — | `driver_id` → table `drivers` |
| Immatriculation véhicule | — | `vehicle_id` → table `vehicles` |
| N° ADS | — | `vehicles.ads_number` |
| Aller/retour à vide lié à hospitalisation | — | `empty_leg_hospitalisation boolean` |
| Tarif kilométrique | — | `km_rate_cents` |
| Supplément local (dont DROM) | — | `local_supplement_cents` |
| N° télépéage | — | `toll_badge_number` |
| Péage | — | `toll_cents` |
| TPMR | — | `is_tpmr boolean` |

## Zone « Tarification »

Le formulaire attend une grille de cinq lignes × trois colonnes. La base stocke
**un seul montant**.

| Champ 606b | Existant | À ajouter |
|---|---|---|
| Nombre total de trajets facturés | — | `invoices.trip_count` |
| Type de forfait FX1 / FX2 | — | `invoices.forfait_kind` |
| Taux de prise en charge | — | `invoices.coverage_rate` |
| Lignes FX, KXN, SX1, PEA, TMR | `amount_cents`, montant unique | table `invoice_lines` : `code`, `base_cents`, `organisme_cents`, `insured_cents` |
| Montant total facture (1→5) | `amount_cents` | dérivé de `invoice_lines` |
| Total part organisme obligatoire (6→10) | — | dérivé |
| Total part assuré (11→15) | — | dérivé |
| Dispense d'avance totale / partielle | — | `invoices.advance_waiver` (enum) |
| Paiement direct | — | `invoices.direct_payment boolean` |

> Les trois totaux doivent se recouper exactement en centimes entiers. Les
> stocker séparément inviterait la dérive : ils sont dérivés de `invoice_lines`,
> et l'instantané seul les fige.

## Zone « Attestation, signature, traçabilité » — entièrement absente

| Champ 606b | À ajouter |
|---|---|
| Fait à, le | `invoices.signed_city`, `signed_on` |
| Signature de l'assuré | `invoices.insured_signature_asset_id` |
| Impossibilité de signer | `invoices.signature_impossible boolean` |
| Refus du transport partagé | `invoices.shared_transport_refused boolean` |
| Subrogation (annexe) | `invoices.subrogation boolean` |
| Instantané figé à la validation | table `b2_invoice_snapshots` : `invoice_id`, `payload jsonb`, `form_version`, `created_at` |
| PDF produit et son empreinte | table `invoice_documents` : `storage_path`, `sha256`, `page_count`, `kind` (principal / annexe) |
| Version du modèle | `b2_invoice_snapshots.form_version = '606b-09/2025'` |
| Lien vers lot B2/SEFi | déjà : `transmission_batch_invoices` |
| Lien vers retours NOEMIE | déjà : `noemie_returns.invoice_id` |

## Annexe — transports multiples

La page 2 détaille jusqu'à **dix trajets par feuillet**. Au-delà, il faut des
feuillets supplémentaires numérotés. Rien ne le modélise :

- `invoices.has_annex boolean` et `annex_sheet_count` ;
- `invoice_documents.sheet_number` pour distinguer les feuillets ;
- la case « transports multiples » de la page 1 se déduit du nombre de trajets.

## Tables à créer

`insureds`, `prescribers`, `drivers`, `vehicles`, `invoice_lines`,
`b2_invoice_snapshots`, `invoice_documents`, `company_tariffs`.

Toutes portent `company_id`, la RLS, les horodatages et les clés étrangères
composites `(id, company_id)` déjà utilisées ailleurs, pour qu'une facture ne
puisse jamais référencer le véhicule d'une autre société.

## Contraintes que ces ajouts devront respecter

- **Additif uniquement.** Aucune suppression de table ni de colonne. `invoices.amount_cents`
  est conservé le temps que `invoice_lines` devienne la source de vérité.
- **Centimes entiers partout.** Aucun flottant dans une donnée financière.
- **Documents isolés par société.** Stockage privé, RLS, URL signée à durée
  limitée.
- **Rien de sensible en journal.** Ni NIR, ni donnée médicale, ni signature, ni
  PDF complet.
- **Une facture validée est immuable.** Une correction produit une révision ou
  un avoir ; elle ne réécrit jamais un document déjà télétransmis.

## Ce qu'il fallait décider avant d'écrire la migration

1. **Assuré : table dédiée ou colonnes sur `patients` ?** Une table permet
   qu'un même assuré couvre plusieurs bénéficiaires — cas courant en famille.
   Recommandation : table dédiée.
2. **Conducteurs et véhicules : référentiel ou texte libre ?** Le prototype les
   saisit en texte. Le 606b exige immatriculation et n° ADS exacts, qui se
   prêtent mal à la ressaisie. Recommandation : référentiel, avec migration des
   valeurs texte existantes.
3. **Barème tarifaire : en base ou en dur ?** Les tarifs conventionnels varient
   par département et par avenant. Recommandation : table versionnée par date
   d'effet, faute de quoi une facture ancienne ne serait plus régénérable à
   l'identique — ce que les critères d'acceptation exigent.

## Ce qui a été réellement écrit — 2026-08-29

Les trois arbitrages ont été tranchés dans le sens recommandé ci-dessus :
`insureds` est une table dédiée, conducteurs et véhicules forment un
référentiel, et `company_tariffs` est versionné par date d'effet avec une
contrainte d'exclusion qui interdit deux barèmes concurrents pour un même code.

Cinq migrations additives, `20260829090000` à `20260829090400`. Leurs rollbacks
ont été éprouvés : appliqués dans l'ordre décroissant, ils restituent exactement
le schéma du 2026-08-28, et les tests d'origine repassent sur ce schéma restitué.

### Écarts entre l'analyse et l'implémentation

| Prévu ici | Écrit | Pourquoi |
|---|---|---|
| `companies.stamp_asset_id`, `signature_asset_id` | `stamp_storage_path`, `signature_storage_path` | Un `asset_id` supposait une table d'actifs qui n'existe pas, et `[storage]` est désactivé dans `config.toml`. Un chemin logique ne crée pas de clé étrangère morte. |
| `invoices.insured_signature_asset_id` | `insured_signature_path` | Même raison. |
| — | **`invoice_transports`** | Absente de l'analyse, et pourtant nécessaire : `invoices.transport_job_id` ne référence qu'un seul trajet, alors que le formulaire en aligne deux par page et dix par feuillet d'annexe. La colonne d'origine est conservée et pointe le premier trajet, ce qui laisse le seed et les lectures existantes intacts. |
| `invoices.has_annex`, `annex_sheet_count` saisis | Colonnes **générées** depuis `trip_count` | Un compteur entretenu à la main finit par diverger. Deux trajets tiennent sur la page principale, chaque feuillet d'annexe en porte dix de plus. |
| `invoices.trip_count` saisi | Recalculé par trigger depuis `invoice_transports` | Même raison. |
| `patients.nir` contrôlé par `CHECK` | Contrôlé par **trigger** | Une violation de `CHECK` écrit `DETAIL: Failing row contains (…)` dans le journal du serveur, donc le NIR en clair. Le trigger lève une exception qui ne cite aucune valeur. |
| Unicité du NIR sur la colonne | Unicité sur `md5(nir)` | Une violation d'unicité recopie la clé dans son message. L'empreinte évite la fuite ; elle ne protège pas le NIR stocké, qui reste en clair sous RLS. |

### Ce que le schéma garantit désormais, et que le code applicatif n'a plus à faire

- Une facture validée est immuable, statut excepté — ainsi que ses lignes et ses
  trajets.
- `dépense réelle = part organisme + part assuré`, en centimes entiers, par
  contrainte.
- Un instantané ne peut être ni réécrit ni supprimé, y compris par le
  propriétaire de la table.
- Un même trajet ne peut pas être facturé deux fois tant que sa facture n'est
  pas annulée.
- Une facture ne couvre qu'un bénéficiaire.
- Deux barèmes ne peuvent pas se chevaucher pour un même code.
- Le chemin d'un document commence par l'identifiant de sa société, ce qui
  permettra à la policy Storage d'isoler sur ce seul préfixe.

### Ce qui reste ouvert

- **Le moteur de rendu PDF.** Le dépôt contient encore le fond statique sans
  champ. Le modèle canonique fourni ensuite contient 278 champs AcroForm. La
  prochaine tranche doit remplacer la ressource après contrôle SHA-256,
  implémenter le mapping, vérifier champs/widgets/apparences, puis produire un
  PDF final aplati. Voir `ACROFORM_FIELD_MAP.md`.
- **Le stockage.** `[storage]` est désactivé dans `config.toml`.
  `invoice_documents.storage_path` est pour l'instant un chemin logique.
- **Le câblage iOS.** Rien de tout ceci n'est encore appelé par l'application :
  voir `VIDEO_MATRIX.md`, dont le constat reste vrai.
