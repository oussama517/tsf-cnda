# État actuel du projet

## Application

- SwiftUI, cible iOS 17+.
- Projet généré avec XcodeGen depuis `project.yml`.
- Bundle ID : `fr.tsf.prototype`.
- Navigation publique : splash, accueil, inscription en trois étapes, connexion et mot de passe oublié.
- Espace connecté : tableau de bord et tiroir latéral contenant 13 rubriques.
- Icône TSF 1024 × 1024 intégrée dans `AppIcon.appiconset`.

Attention : `TSF/Resources` doit rester dans la phase Xcode `Resources`. La déclaration actuelle dans `project.yml` avec `buildPhase: resources` est nécessaire à la compilation de `Assets.car` et de l’icône.

## Persistance locale

Les modèles SwiftData existants sont :

- `UserAccount`
- `Company`
- `Patient`
- `TransportJob`
- `Invoice`
- `TransmissionBatch`
- `NoemieReturn`

Les mots de passe locaux utilisent `KeychainCredentialStore`. Les tests utilisent `MemoryCredentialStore`.

## Points d’extension existants

- `AuthenticationRepository`
- `CredentialStore`
- `DemoSeedService`
- `SwiftDataAuthenticationRepository`
- `SwiftDataBusinessRepository`
- `AppStore`

Créer les implémentations Supabase derrière des protocoles. Les vues ne doivent pas connaître directement le SDK Supabase.

## Données de démonstration

Le seed SwiftData fournit exactement :

- 8 transports aujourd’hui ;
- 3 transports à venir ;
- 5 factures à facturer ;
- 1 facture rejetée.

Les 13 rubriques sont alimentées depuis les données de la société connectée.

## Parcours vidéo et facture B2

Un parcours frontend plus détaillé existe dans `PrototypeWorkflowStore` pour les
patients, prescriptions, transports, PEC+, factures et aperçu PDF. Il reste
principalement en mémoire et n'est pas encore relié de bout en bout à Supabase.

Le 2026-08-29, le contrat frontend B2 a été complété sans modifier le backend :

- profil Structure B2/SEFi, identifiant AM, numérotation et tarifs ;
- bénéficiaire, assuré distinct et centre payeur ;
- identifiants AM/RPPS/FINESS du prescripteur ;
- codes INSEE/FINESS, véhicule, ADS, majoration, transport partagé, tarif,
  supplément, télépéage, retour à vide et TPMR ;
- tarification, taux, ventilation organisme/patient et dispense d'avance ;
- contrôle des champs manquants avec retour vers la fiche source ;
- signatures patient et transporteur séparées ;
- aperçu PDFKit du fond officiel en lecture seule, avec zoom, feuillets dérivés,
  téléchargement, partage et impression encore simulés.

Compléments frontend livrés dans la tranche finale 606b : nom de naissance de
l'assuré, cachet avec aperçu, identité séparée du prescripteur, code de
supplément local, conservation en mémoire des tracés patient/transporteur,
attestation et subrogation, cinq lignes FX/KXN/SX1/PEA/TMR en centimes et
problèmes de complétude regroupés par module avec `fieldKey`. Le contrat exact
est dans `FRONTEND_606B_CONTRACT.md`.

Ces ajouts vivent dans les modèles de présentation de
`PrototypeWorkflowStore`. Claude doit les brancher sur le schéma et les
repositories existants, sans faire des stores SwiftUI une source de vérité.

La nouvelle vidéo et le formulaire officiel `606b-09/2025` sont décrits dans
`SOURCE_REFERENCES.md`, `VIDEO_FUNCTIONAL_SPEC.md` et
`MANDATORY_B2_INVOICE.md`.

## Squelette fonctionnel étendu sous identité TSF (2026-08-30)

L'interface conserve les 13 rubriques et ajoute des sous-menus persistants pour
Structure et Administration. Les nouveaux référentiels mockés ont des IDs
stables et sont immédiatement proposés dans les sélecteurs Prescription et
Transport. Les écrans Véhicules, Chauffeurs, Tarifs, TVA, Options, Factures
libres, Retours NOEMIE, Suivi financier et États restent des modèles de
présentation en mémoire tant que Claude ne les a pas reliés à des repositories.

Les principaux fichiers frontend sont :

- `TSF/Features/AkosPresentationModels.swift` ;
- `TSF/Features/AkosSharedComponents.swift` ;
- `TSF/Features/AkosModuleViews.swift` ;
- `TSF/Core/Models.swift` et `TSF/Core/AppStore.swift` pour la destination
  persistée et son décodage rétrocompatible.

Le contrat de branchement est `AKOSONE_BACKEND_HANDOFF.md`. Il distingue les
services existants à réutiliser des référentiels absents à auditer. Ces mocks ne
remplacent pas les tables Supabase et ne rendent jamais une tarification B2
réglementaire.

## L'aperçu affiche désormais une facture REMPLIE (2026-08-30)

L'aperçu n'est plus un lecteur du fond vierge. Le chaînon qui manquait était
l'écriture : la saisie restait en mémoire de l'appareil, et le moteur de rendu,
qui ne lit qu'un instantané serveur, n'avait rien à remplir.

Le chemin est désormais complet :

```
PrototypeWorkflowStore → PrototypeB2DraftAdapter → B2DraftPayload
  → upsert_b2_invoice_draft (RLS, transactionnelle)
  → apply_invoice_pricing (les cinq lignes, en centimes)
  → b2_invoice_payload → B2InvoiceSnapshot
  → B2FormRenderer → PDF rempli, contrôlé, aplati
```

Ce que cela implique et qu'il ne faut pas défaire :

- l'adaptateur est le SEUL endroit où un type `Prototype*` rencontre un DTO, et
  il vit dans `Features/`. Aucun DTO ne dépend de l'interface ;
- **aucun montant ne quitte l'appareil**. Le payload ne transporte que des
  données observées — distance, passagers, péage, tarif kilométrique. Un test
  le vérifie en inspectant le JSON produit ;
- la ventilation affichée provient du barème serveur et remplace la
  démonstration locale de `pricingPreview()` ;
- l'aperçu se prépare à l'ouverture, avant toute validation : l'utilisateur voit
  sa facture avant de la figer. Le fond vierge reste le repli, accompagné du
  message expliquant pourquoi.

Le modèle AcroForm canonique est installé à
`TSF/Resources/Forms/606b-09-2025-acroform.pdf`, empreinte vérifiée après copie.
Il vit À CÔTÉ du fond plat `606b-09-2025.pdf`, que l'interface conserve : deux
fichiers, deux rôles. Le contrat d'`ACROFORM_FIELD_MAP.md` a été confronté au
modèle réel — 278 noms attendus, 278 présents, aucun écart — et un test le
revérifie contre le fichier à chaque exécution.

### Signatures et validation

L'ancien blocage des deux signatures est levé. La migration
`20260830110000_signature_asset_storage.sql` crée le bucket privé
`signature-assets` et ses policies d'isolation. L'application dépose les tracés
par empreinte, rattache l'attestation patient au transport et la signature
transporteur à la facture avant d'appeler la validation. Ces services existent
et doivent être réutilisés, jamais reconstruits par la tranche AkosOne.

Build de référence après les ajouts d'interface :

```text
xcodebuild -project TSF.xcodeproj -scheme TSF \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
** BUILD SUCCEEDED **
```

Après la tranche d'interfaces AkosOne, la suite a été exécutée sur le simulateur
iPhone 17 : 112 tests réussis, 0 échec et 28 tests d'intégration ignorés lorsque
la stack distante n'est pas configurée (`TEST SUCCEEDED`, le 30 août 2026).

La communication détaillée entre les modules, repositories et tables, ainsi
ainsi que les DTO restant à connecter, est maintenant
documentée dans `MODULE_DATABASE_FLOW.md`.

## Tests actuels

Les tests couvrent notamment :

- absence de mots de passe dans les objets Codable ;
- connexion par `demo` et par e-mail ;
- mauvais mot de passe et compte inconnu ;
- seed idempotent ;
- inscription et doublons e-mail/SIRET ;
- changement de mot de passe ;
- isolation des données par société ;
- persistance après réouverture du conteneur ;
- contenu des 13 rubriques ;
- compteurs du tableau de bord ;
- protection contre la double soumission.

Commande de référence :

```bash
xcodebuild -project TSF.xcodeproj \
  -scheme TSF \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/tsf-derived \
  CODE_SIGNING_ALLOWED=NO test
```

## Fichiers à examiner en priorité

- `TSF/Core/PersistenceModels.swift`
- `TSF/Core/PersistenceServices.swift`
- `TSF/Core/AppStore.swift`
- `TSF/Core/Models.swift`
- `TSF/Features/AuthViews.swift`
- `TSF/Features/RegistrationView.swift`
- `TSF/Features/AuthenticatedViews.swift`
- `TSFTests/TSFTests.swift`
