# Passation backend — squelette fonctionnel AkosOne sous identité TSF

## Périmètre et source

Cette tranche ajoute à l'interface TSF le squelette fonctionnel décrit dans :

- source locale : `/Users/oussamaolt/Downloads/AkosOne Documentation Complete 2.md` ;
- SHA-256 vérifié : `adf5c85dfa0a40b46a6eadd4e4652ad60e2ed4d6783f7542a8efb5a6672ceef5`.

Cette source est une référence fonctionnelle, jamais une charte graphique. Le
nom, le logo, l'icône, le splash, les couleurs, l'authentification et les
composants visuels TSF sont intouchables.

Codex a ajouté des modèles de présentation et des écrans SwiftUI mockés. Claude
doit connecter ces écrans derrière des protocols et repositories, sans importer
les types `Prototype*` dans les DTO, sans redessiner le parcours et sans rendre
les vues dépendantes du SDK Supabase.

## Contrat de communication entre modules

```text
SwiftUI TSF
→ protocol de repository métier
→ DTO indépendant des vues
→ Supabase sous RLS et company_id dérivé de la session
→ validation de complétude
→ B2InvoiceSnapshot immuable
→ moteur tarifaire serveur en centimes
→ remplissage des 278 champs AcroForm
→ aplatissement et stockage privé
→ lot B2/SEFi
→ retours NOEMIE
→ suivi financier
```

Les identifiants stables des référentiels doivent être propagés de bout en bout.
Les libellés présents dans les brouillons SwiftUI ne sont que des copies
d'affichage rétrocompatibles et ne constituent pas une clé métier.

## Matrice écran → modèle frontend → repository → table/RPC

| Écran/action | Modèle de présentation | Repository attendu | Table ou RPC cible | État backend |
|---|---|---|---|---|
| Patients / assuré distinct | `PrototypePatientDraft` | `PatientRepository` | `patients`, `insureds` | existant, à relier |
| Prescriptions | `PrototypePrescriptionDraft` | `PrescriptionRepository` | `prescriptions`, `prescribers` | existant, à relier |
| Caisses | `PrototypeReferenceItem` | `HealthFundRepository` | `health_funds` | absent, à auditer/créer |
| Mutuelles | `PrototypeReferenceItem` | `MutualRepository` | `mutuals` | absent, à auditer/créer |
| Prescripteurs | `PrototypeReferenceItem` | `PrescriberRepository` | `prescribers` | table existante |
| Véhicules | `PrototypeVehicleReference` | `VehicleRepository` | `vehicles` | table existante, vérifier rappels |
| Chauffeurs | `PrototypeDriverReference` | `DriverRepository` | `drivers` | table existante |
| Sites | `PrototypeReferenceItem` | `SiteRepository` | `sites` | absent |
| Articles | `PrototypeReferenceItem` | `ArticleRepository` | `articles` | absent |
| Clients divers | `PrototypeReferenceItem` | `MiscClientRepository` | `miscellaneous_clients` | absent |
| Contacts | `PrototypeReferenceItem` | `ContactRepository` | `contacts` | absent |
| Codes postaux | `PrototypeReferenceItem` | `PostalCodeRepository` | référentiel national ou `postal_codes` | décision à documenter |
| Tarifs versionnés | `PrototypeTariffReference` | `TariffRepository` | `company_tariffs`, `tariff_parameters`, `applicable_tariff` | existant ; ne pas dupliquer le moteur |
| TVA datée | `PrototypeVATReference` | `VATRepository` | `vat_rates` | absent |
| Modes de règlement | `PrototypeReferenceItem` | `PaymentMethodRepository` | `payment_methods` | absent |
| Options société | `PrototypeCompanyB2Profile` | `CompanyRepository` | `companies` + configuration additive | partiel |
| Transports / agenda | `PrototypeTransportDraft` | `TransportRepository` | `transport_jobs`, `transport_attestations` | existant, à relier |
| Signature patient | tracé du workflow | `SignatureRepository` | `signature_assets`, `attest_transport` | existant ; réutiliser |
| Facture B2 | `PrototypeInvoiceDraft` + adaptateur | `B2InvoiceRepository` | `upsert_b2_invoice_draft`, `apply_invoice_pricing`, `b2_invoice_payload` | chaîne existante |
| Factures libres | `PrototypeFreeInvoice` | `FreeInvoiceRepository` | `free_invoices`, `free_invoice_lines` | absent |
| Paiements | `PrototypeFinancialEntry` | `PaymentRepository` | `payments` | absent |
| Avoirs | `PrototypeFinancialEntry` | `CreditNoteRepository` | `credit_notes` | absent |
| Télétransmissions | modèles existants | `TransmissionRepository` | `transmission_batches`, `transmission_files`, `build_b2_file` | existant |
| Retours NOEMIE | `PrototypeNoemieReturnItem` | `NoemieRepository` | `noemie_returns`, `register_noemie_return` | existant, compléter lecture/détail |
| États/export | `PrototypeReportRequest` | `ReportRepository` | RPC de rapports ou vues SQL | absent ; export serveur à concevoir |

## Communication et invariants

1. Toute ligne métier appartient à une société. Le client ne choisit jamais un
   `company_id` faisant autorité : Supabase le dérive de la session et RLS le
   contrôle.
2. Patient/assuré alimente la prescription ; la prescription et les
   référentiels alimentent le transport ; les transports terminés et signés
   alimentent la facture.
3. Un référentiel archivé reste lisible par les documents historiques. Les
   factures validées conservent leur instantané, même si un véhicule, un tarif
   ou une mutuelle est ensuite modifié.
4. Les calculs SwiftUI sont explicitement mockés. Seuls `applicable_tariff`,
   `apply_invoice_pricing` et les moteurs serveur peuvent produire un montant
   réglementaire.
5. Tous les montants utilisent des centimes entiers et chaque ventilation
   vérifie `dépense réelle = organisme + assuré`.
6. NIR, tracés de signatures et PDF complets ne doivent jamais apparaître dans
   les logs, erreurs analytiques ou seeds publics.
7. Les documents validés et lots sont immuables. Un retour NOEMIE ajoute un
   événement et ne réécrit pas rétroactivement la facture ou son snapshot.

## Services existants à préserver

Réutiliser les tables, RLS et fonctions déjà livrées pour sociétés, profils,
patients, assurés, prescripteurs, prescriptions, conducteurs, véhicules,
transports, attestations, tarifs, factures, lignes, snapshots, signatures,
documents, lots B2 et retours NOEMIE.

Réutiliser notamment :

- `upsert_b2_invoice_draft` ;
- `apply_invoice_pricing` et `applicable_tariff` ;
- `b2_invoice_readiness`, `b2_invoice_payload`, `validate_invoice` ;
- `register_signature_asset`, `attest_transport`, `sign_invoice_as_carrier` ;
- `register_invoice_document` ;
- `create_transmission_batch`, `build_b2_file` ;
- `register_noemie_return`.

Il est interdit de refaire le moteur AcroForm, le mapping des 278 champs, les
signatures, le moteur tarifaire ou la chaîne B2 déjà livrés. Toute migration
doit être additive, précédée d'un audit, documentée et couverte par des tests
SQL/RLS d'isolation entre au moins deux sociétés.

## Tranches recommandées pour Claude

1. Auditer les tables absentes et définir les protocols Swift sans brancher le
   SDK dans les vues.
2. Connecter les référentiels Structure existants, puis ajouter les référentiels
   réellement absents par migrations additives.
3. Relier les IDs de référentiels aux prescriptions et transports, en conservant
   les snapshots historiques.
4. Implémenter factures libres, règlements et avoirs séparément de la facture B2.
5. Relier NOEMIE, suivi financier et états aux données serveur.
6. Valider le parcours complet Structure → Patient → Prescription → Transport →
   Signature → B2 → PDF → Lot → NOEMIE, puis compiler et tester sur iPhone 17.

À chaque tranche : présenter les fichiers, migrations, policies RLS, tests,
résultat du build et écarts restants. Ne pas appliquer de migration destructive
sans accord explicite.
