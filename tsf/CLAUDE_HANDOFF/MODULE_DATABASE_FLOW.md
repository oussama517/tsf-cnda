# Communication modules, repositories et base de données

## But de ce document

Ce document décrit l'état réel à reprendre et le flux attendu entre les écrans
SwiftUI, les repositories, Supabase, le moteur B2 et le stockage documentaire.
Il ne demande pas de redessiner les écrans. Il transforme les brouillons en
mémoire en données serveur fiables, isolées par société et utilisables pour
générer la facture 606b.

## Situation actuelle vérifiée

Le backend n'est pas vide : les migrations Supabase, la RLS, les tables B2,
l'instantané JSON et plusieurs RPC existent déjà.

- L'authentification distante, la restauration de session et l'inscription
  Supabase sont présentes.
- Le tableau de bord distant utilise `dashboard_summary()`.
- Patients est le premier module réellement branché à Supabase, par
  `PatientRepository` et `SupabasePatientRepository`, avec cache SwiftData.
- `SupabaseBusinessRepository.rows(...)` renvoie encore le fallback local pour
  les douze autres rubriques.
- Prescription, PEC+, Transport, Facturation, signatures et aperçu PDF sont
  encore pilotés principalement par `PrototypeWorkflowStore` en mémoire.
- Les migrations `20260829090000` à `20260829140000` ont déjà créé les
  référentiels et le socle B2. Ne jamais réécrire une migration déjà appliquée :
  toute correction doit passer par une nouvelle migration additive et son
  rollback.
- `public.b2_invoice_readiness()`, `public.b2_invoice_payload()`,
  `public.validate_invoice()`, `public.set_invoice_transports()` et
  `public.register_invoice_document()` existent, mais doivent être audités et
  complétés pour le nouvel AcroForm et les signatures distinctes.

## Modifications frontend déjà réalisées

L'inventaire définitif et les noms des types de présentation sont décrits dans
`FRONTEND_606B_CONTRACT.md`. En complément des premiers écrans listés ci-dessous,
la dernière tranche conserve les tracés de signatures pendant la session,
présente les cinq lignes tarifaires en centimes, expose le cachet fixe et le nom
de naissance de l'assuré, ajoute `module/fieldKey` aux problèmes de complétude
et affiche le véritable fond 606b avec PDFKit. Aucun de ces types `Prototype*`
ne doit être réutilisé comme DTO ou payload Supabase.

Les ajouts suivants forment le contrat de présentation à connecter :

- `PrototypeWorkflowStore` contient les routes de correction Structure,
  Patient, Transport et signature transporteur.
- `PrototypeB2CompanyProfile` collecte numéro AM, paramètres B2/SEFi, lieu de
  signature et paramètres tarifaires.
- `PrototypeB2PatientDetails` collecte centre de paiement et assuré différent
  du bénéficiaire.
- La prescription collecte AM, RPPS, structure, type AM/FINESS/SIRET et numéro
  de prescription en ligne.
- Le transport collecte horaires réels, INSEE/FINESS, conducteur, véhicule,
  immatriculation, ADS, majoration, trajet seul, abattement partagé, retour à
  vide, tarif kilométrique, supplément local, télépéage, péage et TPMR.
- La fin de transport collecte lieu/date, attestation patient, refus du
  transport partagé, signature ou impossibilité de signer.
- La préfacturation collecte volet, mode B2/SEFi, FX1/FX2, taux de prise en
  charge, ventilation organisme/patient, dispense d'avance et paiement direct.
- Le contrôle de facture liste les données manquantes et ouvre le module source
  sans effacer le brouillon.
- La signature manuelle du transporteur est séparée de celle du patient.
- L'aperçu PDF propose zoom, téléchargement, partage et impression simulés.

Ces types sont des modèles de présentation. Ils ne doivent ni devenir des DTO
serveur ni être sérialisés comme source de vérité.

### Fichiers Swift concernés

- `TSF/Features/PrototypeWorkflowStore.swift` : routes, brouillons B2, contrôles
  de complétude temporaires, signatures et état des factures.
- `TSF/Features/PrototypeModuleViews.swift` : saisie Patient/assuré et centre de
  paiement.
- `TSF/Features/PrototypeTransportFlowViews.swift` : assistant Transport et
  attestation/signature patient.
- `TSF/Features/PrototypeBillingFlowViews.swift` : prescription, préfacturation,
  correction des sources, signature transporteur et aperçu PDF.
- `TSF/Features/PrototypeWorkflowCoordinator.swift` : navigation vers les
  écrans de correction B2.
- `TSF/Features/SupportingModuleViews.swift` : accès Structure B2 et affichage
  des référentiels conducteurs/véhicules.

La tranche frontend n'a modifié aucune migration, table, policy, RPC,
Edge Function ou implémentation Supabase. Le backend actuel provient des
tranches précédentes et doit être audité avant d'être prolongé.

## Architecture de communication obligatoire

```text
SwiftUI View
  -> ViewModel/AppStore observable
  -> protocole Repository métier
  -> implémentation Supabase + cache SwiftData contrôlé
  -> table ou RPC Postgres sous RLS
  -> DTO Codable séparé
  -> état de vue

Validation facture
  -> InvoiceRepository.readiness(invoiceID)
  -> correction dans le module source
  -> InvoiceRepository.validate(invoiceID, version attendue, signature)
  -> B2InvoiceSnapshot immuable
  -> RenderB2Invoice(snapshotID)
  -> PDF AcroForm rempli, contrôlé et aplati
  -> stockage privé + invoice_documents
  -> URL signée temporaire pour aperçu/partage
  -> lot B2/SEFi
  -> retour NOEMIE
```

Règles :

1. Aucune vue ne doit importer ou appeler directement le SDK Supabase.
2. Un seul `SupabaseClient` partagé conserve la session.
3. La société vient de `auth.uid()` puis `profiles.company_id`; ne jamais faire
   confiance à un `company_id` proposé par l'iPhone.
4. Les mutations composées utilisent une RPC transactionnelle, pas plusieurs
   écritures indépendantes depuis l'interface.
5. Chaque DTO distant est séparé des modèles SwiftData et des brouillons UI.
6. Le cache hors ligne ne crée pas de file de mutations tant que les conflits,
   l'idempotence et la reprise ne sont pas définis explicitement.
7. Une facture validée est rendue uniquement depuis son instantané, jamais
   depuis les tables métier courantes.

## Modules et tables sources

| Module SwiftUI | Tables principales | Relations et responsabilité |
| --- | --- | --- |
| Authentification | `auth.users`, `profiles` | GoTrue porte e-mail/mot de passe; `profiles` porte identité, rôle et société. |
| Structure | `companies`, `company_activities` | Données fixes du transporteur, numéro AM, B2/SEFi, lieu de signature et activités. |
| Conducteurs | `drivers`, `profiles` | Référentiel société; un conducteur peut être lié à un compte sans que ce soit obligatoire. |
| Véhicules | `vehicles` | Immatriculation, ADS, commune/département/caisse ADS, TPMR et état actif. |
| Tarifs | `company_tariffs` | Barèmes versionnés et non chevauchants, calculés à la date du transport. |
| Patients | `patients`, `insureds` | Bénéficiaire dans `patients`; assuré distinct normalisé dans `insureds`. |
| Prescriptions | `prescriptions`, `prescribers` | Prescription liée au patient et aux transports; prescripteur réutilisable. |
| PEC+ | `prescriptions.pec_payload` ou table d'audit dédiée | Conserver le résultat utile et sa traçabilité, jamais les identifiants PEC+. |
| Transports | `transport_jobs`, `shared_transport_groups` | Faits planifiés et réels, patient, conducteur, véhicule, coûts et partage. |
| Attestation fin de transport | migration à compléter | La vue signe un transport; le schéma actuel porte surtout l'attestation sur `invoices`. Auditer et créer une source par transport si la règle métier l'exige. |
| Factures | `invoices`, `invoice_transports`, `invoice_lines` | En-tête, liste ordonnée de trajets et cinq composantes tarifaires en centimes. |
| Instantané B2 | `b2_invoice_snapshots` | Copie immuable de toutes les données ayant produit le document. |
| Documents | `invoice_documents`, Storage privé | PDF principal/annexes, SHA-256, taille, pages et chemin préfixé par société. |
| Télétransmissions | `transmission_batches`, `transmission_batch_invoices` | Lots idempotents; une facture ne peut appartenir qu'à un lot actif. |
| NOEMIE | `noemie_returns` | Retour 531/900 rattaché au lot et/ou à la facture sans modifier le PDF. |

## Flux métier à implémenter

### 1. Structure et référentiels

- Charger `companies`, `drivers`, `vehicles` et le tarif effectif via des
  repositories dédiés.
- Restreindre la modification Structure/Options aux rôles autorisés.
- Enregistrer le cachet de société séparément. Il ne remplace jamais la
  signature manuelle du transporteur sur une facture.
- Désactiver les conducteurs et véhicules historiques au lieu de les supprimer
  lorsqu'ils sont déjà référencés.

### 2. Patient et assuré

- Étendre le DTO patient avec tous les champs déjà présents en base, notamment
  adresse, code postal et rang de naissance ajoutés par la migration CNDA.
- Une sauvegarde avec assuré distinct doit créer ou mettre à jour `insureds`,
  puis affecter `patients.insured_id`, dans une transaction ou RPC.
- Une sauvegarde « bénéficiaire = assuré » met `insured_id` à `NULL` sans
  supprimer automatiquement un assuré encore utilisé par un autre patient.
- Les erreurs NIR restent génériques et ne doivent jamais recopier le numéro
  dans les logs.

### 3. Prescription et PEC+

- Créer `PrescriptionRepository` et des DTO complets pour `prescriptions` et
  `prescribers`.
- Lier explicitement la prescription au patient et aux transports concernés;
  ne pas sélectionner implicitement « la dernière » si plusieurs prescriptions
  sont compatibles sans règle métier définie.
- PEC+ reçoit les identifiants en mémoire, appelle un adaptateur, efface le mot
  de passe à la fermeture et conserve seulement le résultat nécessaire, sa
  date, sa version et son statut.
- Une intégration externe réelle doit être cachée derrière `PECEngine`; les
  écrans continuent de fonctionner avec une implémentation mock.

### 4. Transport et signature patient

- Créer `TransportRepository` et charger les listes Patient, Prescription,
  Conducteur et Véhicule depuis leurs repositories.
- Écrire `transport_jobs` avec les identifiants, jamais avec des copies texte
  comme source principale. Les libellés sont copiés seulement dans
  `B2InvoiceSnapshot` lors de la validation.
- Le contrôle des chevauchements doit être une RPC serveur, afin de tenir compte
  des modifications faites depuis un autre appareil.
- Distinguer `scheduled_at` de `departure_at` et `arrival_at`.
- Persister l'attestation de fin de chaque transport avec lieu, date, statut de
  signature, impossibilité, refus du partage et actif de signature privé.
- Ne pas réutiliser automatiquement cette signature comme signature
  transporteur de la facture.

### 5. Préfacturation et validation

- Créer `InvoiceRepository` avec au minimum : création de brouillon, sélection
  ordonnée des transports, calcul tarifaire, readiness, signature transporteur,
  validation et métadonnées documentaires.
- Utiliser `set_invoice_transports()` pour l'agrégation et interdire plusieurs
  bénéficiaires ou la double facturation d'un même trajet.
- Calculer FX/KXN/SX1/PEA/TMR côté serveur, en centimes, à partir du barème
  applicable. L'iPhone affiche le résultat mais ne décide pas du montant final.
- `base_cents = organisme_cents + insured_cents` doit rester garanti ligne par
  ligne et au total.
- `b2_invoice_readiness()` doit renvoyer `code`, `sourceModule`, `sourceID`,
  `fieldKey`, `message` et `severity`. Le frontend mappe `sourceModule/sourceID`
  vers les routes déjà présentes.
- Ajouter un contrôle de concurrence (`expected_updated_at` ou version) à la
  validation afin d'éviter de figer un brouillon modifié ailleurs.
- La signature transporteur doit être capturée manuellement pour chaque facture
  et stockée comme actif privé lié à cette facture. Le schéma actuel ne possède
  pas encore un champ d'actif de signature transporteur clairement distinct :
  ajouter une migration additive.

### 6. Instantané et moteur PDF

- Faire évoluer `b2_invoice_snapshots` vers le contrat typé décrit dans
  `B2_BACKEND_CONTRACT.md`, avec version du formulaire et SHA-256 du modèle.
- Auditer le payload actuel : il contient encore des structures JSON génériques
  et ne couvre pas nécessairement les deux signatures et tous les 278 champs.
- Le moteur reçoit uniquement `snapshot_id`, charge le payload immuable et
  remplit les noms exacts de `ACROFORM_FIELD_MAP.md`.
- Page principale : au maximum aller et retour. Au-delà, produire des annexes
  ordonnées par groupes de dix transports.
- Contrôler valeurs `/V`, widgets et apparences, puis aplatir le document final.
- Enregistrer le document dans un bucket privé, calculer son SHA-256, appeler
  `register_invoice_document()` et fournir une URL signée courte.
- La régénération du même snapshot et de la même version de moteur doit produire
  les mêmes données et un rendu fonctionnellement identique. Documenter les
  métadonnées qui peuvent empêcher une identité binaire stricte.

### 7. Télétransmission et NOEMIE

- Ne rendre éligible qu'une facture validée possédant un document final aplati
  et l'instantané correspondant.
- Le lot référence la facture, le snapshot et/ou l'empreinte documentaire; il
  ne relit pas les données métier pour reconstruire la facture.
- L'envoi B2/SEFi est un moteur injectable et idempotent. Tant qu'il n'est pas
  certifié, conserver un adaptateur simulé clairement identifié.
- Un retour NOEMIE modifie les états financiers et de transmission, jamais le
  snapshot ni le PDF déjà envoyé.

## Écarts critiques à traiter en premier

> **Point d'avancement 2026-08-30.** Les écarts 3, 4, 7 et 8 sont traités, et
> l'écart 1 l'est pour la chaîne 606b. Voir « Ce qui est branché » ci-dessous.

1. Ajouter les repositories/DTO pour Structure, Assuré, Prescription,
   Prescripteur, Conducteur, Véhicule, Transport, Facture, Document, Lot et
   NOEMIE; Patients seul est connecté aujourd'hui.
2. Étendre `PatientDTO` aux colonnes CNDA récentes.
3. Définir la persistance de l'attestation par transport.
4. Ajouter la signature transporteur réellement propre à chaque facture.
5. Aligner `b2_invoice_readiness()` sur le nouveau contrat de problèmes et les
   routes frontend.
6. Compléter l'instantané avec `template_sha256`, données typées et toutes les
   sources des 278 champs.
7. Remplacer de façon contrôlée le PDF statique embarqué par le modèle AcroForm
   canonique après vérification SHA-256.
8. Activer le stockage privé et écrire le worker de remplissage/aplatissement.
9. Remplacer progressivement les douze fallbacks restants sans retirer le mode
   local ni casser la navigation.

## Ce qui est branché (2026-08-30)

La chaîne 606b écrit désormais sur le serveur par une seule RPC
transactionnelle, `public.upsert_b2_invoice_draft(jsonb)`
(`supabase/migrations/20260830100000_b2_invoice_draft.sql`).

Elle **compose** les briques existantes plutôt que de les redéfinir —
`set_invoice_transports`, `attest_transport`, `apply_invoice_pricing`,
`next_invoice_number` — comme `B2_BACKEND_CONTRACT.md` le demande : « ne pas
créer un doublon de RPC uniquement pour suivre ce document ».

| Étape | Ce qui la porte |
|---|---|
| La saisie devient un payload | `TSF/Features/PrototypeB2DraftAdapter.swift`, fonction pure |
| Le payload monte au serveur | `TSF/Core/B2DraftRepository.swift` |
| Le serveur écrit et chiffre | `upsert_b2_invoice_draft` → `apply_invoice_pricing` |
| L'instantané redescend | `b2_invoice_payload` → `B2InvoiceSnapshot` |
| Le formulaire se remplit | `B2FormFiller` puis `B2FormRenderer`, aplatissement compris |
| L'aperçu l'affiche | `PrototypeInvoicePDFView`, sur `.rendered(Data)` |

Trois invariants tenus, et qu'il ne faut pas défaire :

- **aucun montant ne quitte l'appareil** : le payload ne porte que des données
  observées. Un test inspecte le JSON produit pour s'en assurer ;
- l'adaptateur est le seul point de contact entre un type `Prototype*` et un
  DTO, et il vit dans `Features/` ;
- une facture validée refuse d'être réécrite (`invoice_frozen`).

Ce qui manque encore pour valider : les deux signatures, et le bucket privé
qui doit recevoir les tracés. `register_signature_asset` fabrique déjà le chemin
`<company>/signatures/<kind>/<sha>.png`, mais aucun bucket ne l'accueille.

### Un défaut de schéma repéré au passage

`prescriptions.transport_job_id` porte une clé étrangère **composite**
`on delete set null` qui annule aussi `company_id`, colonne `NOT NULL` :
supprimer un transport rattaché à une prescription échoue avec un message qui
n'évoque ni l'un ni l'autre. Le contournement est d'ordonner les suppressions —
prescription d'abord — mais la contrainte mériterait d'être revue.

## Tranches recommandées

1. **Référentiels** : Structure, conducteurs, véhicules, tarifs + tests RLS.
2. **Prescription** : assuré, prescripteur, prescription, PEC+ mock persistant.
3. **Transport** : transport complet, chevauchements et attestation patient.
4. **Facture** : brouillon, transports ordonnés, calculs, readiness et signature
   transporteur.
5. **Snapshot/PDF** : AcroForm, annexes, aplatissement, stockage privé.
6. **Transmission** : lots, états, retours NOEMIE et reprise idempotente.

Chaque tranche doit laisser `BUILD SUCCEEDED`, les tests Swift verts et les
tests SQL/RLS verts. Claude doit présenter toute migration destructive avant de
l'exécuter; la préférence reste une migration additive et réversible.
