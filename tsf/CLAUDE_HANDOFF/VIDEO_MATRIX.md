# Matrice fonction → vue → moteur → repository → table/RPC → test

Matrice exigée par `VIDEO_FUNCTIONAL_SPEC.md` et `START_PROMPT.md`, établie au
2026-08-29 par lecture du code, pas par lecture de la documentation.

**Limite assumée** : la vidéo n'a pas été visionnée. Cette matrice confronte
`VIDEO_FUNCTIONAL_SPEC.md` au code réellement écrit. Là où la spécification
écrite ne suffit pas à décider d'un schéma, la colonne « Réserve » le dit.

## Comment lire l'état

- **Persisté** : la donnée survit à une relance et respecte la RLS.
- **Mémoire** : la vue fonctionne, mais `PrototypeWorkflowStore` perd tout au
  redémarrage. Rien n'atteint Supabase.
- **En dur** : la vue affiche des valeurs littérales écrites dans le code.
- **Absent** : rien n'existe.

## Vue d'ensemble

L'essentiel tient en une phrase : **les écrans sont faits, la persistance ne
l'est pas**. Sur les douze étapes du parcours filmé, deux sont persistées de
bout en bout au 2026-08-29 — le tableau de bord et les patients. Le travail
restant n'est donc pas du SwiftUI : c'est la colonne « Repository », encore vide
presque partout.

| # | Fonction observée | Vue SwiftUI | Moteur | Repository | Table / RPC | Test | État |
|---|---|---|---|---|---|---|---|
| 0 | Tableau de bord | `AuthenticatedViews` | `AppStore.refreshAuthenticatedData` | `SupabaseBusinessRepository` | `dashboard_summary()` | `testDashboardComesFromTheServer` | **Persisté** |
| 1 | Menu latéral → rubrique | `AuthenticatedViews.moduleView` | `AppStore.select` | — | — | `testMenuOrderIsStable` | Navigation seule |
| 2 | Liste patients, ajout, recherche | `PrototypePatientsModuleView` | `PrototypeWorkflowStore.loadPatients` / `savePatient` | `SupabasePatientRepository` (cache `SwiftDataPatientRepository`) | `patients` | `PatientTests`, `SupabasePatientIntegrationTests` | **Persisté** |
| 2b | Scan d'un patient | `PrototypePatientsModuleView` | — | **aucun** | — | aucun | **Absent** — ouvre l'éditeur, plus de fiche inventée |
| 3 | Prescriptions d'un patient | `PrototypePrescriptionsModuleView` | `store.prescription` | **aucun** | `prescriptions` | aucun | **Mémoire** |
| 4 | Détail prescription et prise en charge | `PrototypePrescriptionReviewView` | `store.loadPrescriptionDraft` | **aucun** | `prescriptions` | aucun | **Mémoire** |
| 5 | Connexion PEC+ simulée | `PrototypePECLoginView` | `store.pecAction` | **aucun** | — | aucun | **Mémoire**, non persistée par conception |
| 6 | Intégration du retour PEC+ | `PrototypePECResultView` | `store.clearPECCredentials` | **aucun** | — | aucun | **Mémoire** |
| 7 | Transports aller/retour | `PrototypeTransportsModuleView` | `store.startTransport` | **aucun** | `transport_jobs` | aucun | **Mémoire** |
| 8 | Saisie, modification, duplication | `PrototypeTransportFlowViews` | `saveTransport`, `duplicateTransport`, `evaluateConflicts` | **aucun** | `transport_jobs` | aucun | **Mémoire** |
| 8b | Signature d'un transport | route `.signature` | `store.signTransport` | **aucun** | — | aucun | **Mémoire** |
| 9 | Facture temporaire depuis transports | `PrototypeInvoicePreparationView` | `prepareInvoice`, `createInvoice` | **aucun** | `invoices` | aucun | **Mémoire** |
| 10 | Contrôles paiement / transport / tarification | `PrototypeInvoiceDetailView` | `store.invoice` | **aucun** | — | aucun | **Mémoire** |
| 11 | Validation et aperçu PDF deux pages | `PrototypeInvoicePDFView` | — | **aucun** | — | aucun | **Absent** — vue SwiftUI, pas un PDF |
| 12 | Suppression avec confirmation | modules prototype | `deleteTransport` | **aucun** | — | aucun | **Mémoire** |
| — | Structure, conducteurs, véhicules, utilisateurs | `SupportingModuleViews` | — | **aucun** | `companies` | aucun | **En dur** |
| — | Rubriques restantes | `SupportingModuleView` | `AppStore.refreshSectionRows` | `SwiftDataBusinessRepository` | SwiftData local | `testDemoDashboardAndAllSectionsComeFromSwiftData` | Local seulement |

## Points qui demandent une décision avant de coder

**L'aperçu PDF n'est pas un PDF.** `PrototypeInvoicePDFView` est une vue SwiftUI
qui imite la mise en page. Elle ne peut être ni imprimée fidèlement, ni
partagée, ni archivée, ni comparée à l'original. Le nouveau modèle canonique
contient 278 champs AcroForm : le moteur doit les remplir, vérifier valeurs,
widgets et apparences, puis aplatir le document validé. C'est un travail
distinct, pas une évolution de cette vue. Voir `ACROFORM_FIELD_MAP.md`.

**Le scan patient n'a pas de spécification.** La vidéo montre un bouton ; la
spécification écrite dit « scan simulé ». Rien n'indique ce qui est scanné —
carte Vitale, ordonnance, code-barres — ni ce qu'on en extrait. Réserve : à
préciser avant tout schéma. Depuis le branchement de la rubrique, le bouton
ouvre une fiche vierge au lieu d'enregistrer une identité inventée : maintenant
que les patients partent au serveur, une fiche mockée deviendrait une vraie
ligne dans une vraie base.

**PEC+ n'a pas de contrat de données figé.** `VIDEO_FUNCTIONAL_SPEC.md` énumère
les champs du retour (tiers payant AMO/AMC, nature d'assurance, dates de droits,
régime, organisme, centre de gestion, taux). Le prototype en stocke une partie
dans `PrototypeCoverageDraft`. Réserve : ces champs doivent être arbitrés une
fois, puisqu'ils alimenteront directement la zone « prescripteur et prise en
charge » du 606b.

**Un test a perdu sa portée sans le signaler.**
`testDemoDashboardAndAllSectionsComeFromSwiftData` vérifie les treize rubriques
au niveau du repository, mais cinq d'entre elles n'y passent plus. Le test reste
juste ; il ne couvre simplement plus ce que l'utilisateur voit. À reprendre
quand les modules seront câblés.

**Aucune ligne du prototype n'est testée.** Les 4 000 lignes ajoutées n'ont
aucun test. Le câblage progressif doit s'accompagner de tests, sinon la
persistance sera introduite sans filet.

## Ordre de travail qui découle de cette matrice

La colonne « Repository » est vide partout où la colonne « Table » est déjà
remplie : le schéma existe pour patients, prescriptions, transports et factures,
mais rien ne l'atteint. Toutefois ce schéma **ne suffit pas** au 606b — voir
`B2_FIELD_GAP.md`. Câbler d'abord les repositories sur le schéma actuel
obligerait à les reprendre dès l'ajout des champs réglementaires.

D'où l'ordre retenu : étendre le schéma par migrations additives, construire
`B2InvoiceSnapshot` et le moteur PDF, puis câbler les modules du haut du
parcours vers le bas.

## Données de la vidéo encore présentes dans le code — à traiter

`SOURCE_REFERENCES.md` interdit sans réserve de recopier dans le code les noms
et identifiants figurant dans la vidéo. Les identités patients du prototype en
venaient ; elles ont été remplacées par des fiches fictives alignées sur
`supabase/seed.sql` lors du branchement de la rubrique Patients.

**Il en reste, dans les valeurs par défaut du parcours transport et
facturation** — un nom de conducteur, une immatriculation, une adresse de
domicile, un établissement et une caisse, tous reconnaissables :

- `TSF/Features/PrototypeWorkflowStore.swift` : `PrototypeTransportDraft`
  (lignes 107 à 114 et 137), et le graphe de démonstration (lignes 595 à 628) ;
- `TSF/Features/PrototypeTransportFlowViews.swift` : lignes 268 à 348 ;
- `TSF/Features/PrototypeBillingFlowViews.swift` : ligne 593.

Ces valeurs relèvent de la tranche Transports et n'ont pas été touchées ici :
les modifier au passage aurait mélangé deux tranches sans que rien ne le teste.
Elles doivent l'être **avant** que ces rubriques partent au serveur, faute de
quoi elles cesseraient d'être de simples chaînes dans un dépôt pour devenir des
lignes dans une base.
