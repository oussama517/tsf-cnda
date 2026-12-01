# Contrat final des interfaces 606b pour Claude

## Frontière de responsabilité

Codex a complété uniquement les modèles de présentation et les vues SwiftUI.
Les valeurs sont conservées en mémoire dans `PrototypeWorkflowStore` pour
valider l'ergonomie. Elles ne sont ni des DTO, ni un instantané réglementaire,
ni une nouvelle source de vérité.

Le fond affiché par l'iPhone est le PDF statique officiel
`TSF/Resources/Forms/606b-09-2025.pdf`. Il est ouvert en lecture seule avec
PDFKit. Le moteur backend doit utiliser le modèle AcroForm canonique de 278
champs décrit dans `SOURCE_REFERENCES.md` et `ACROFORM_FIELD_MAP.md`.

## Inventaire interface -> source persistante

| Écran SwiftUI | Valeurs présentées | Source backend attendue |
| --- | --- | --- |
| Structure / Profil B2 | raison sociale, adresse, n° AM, B2/SEFi, lieu de signature, numérotation, tarifs, cachet | `companies`, `company_tariffs`, stockage privé du cachet |
| Patient / Assuré | identité et nom de naissance, NIR, naissance, centre payeur, section mutualiste, assuré distinct, accident tiers | `patients`, `insureds` |
| Prescription | identité prescripteur, AM, RPPS, structure, type AM/FINESS/SIRET, identifiant, prescription en ligne, prise en charge | `prescribers`, `prescriptions`, résultat PEC+ sans credentials |
| Transport | dates/heures, adresses, INSEE/FINESS, conducteur, véhicule, ADS, majoration, voyageurs, trajet seul, abattement, distance, retour à vide, tarif, supplément, télépéage, péage, TPMR | `transport_jobs`, `drivers`, `vehicles`, `company_tariffs` |
| Attestation patient | confirmation, subrogation, refus partagé, lieu/date, impossibilité, tracé tactile | attestation versionnée par transport + actif privé de signature |
| Préfacturation | volet, B2/SEFi, transports ordonnés, FX1/FX2, taux, dispense, paiement direct, subrogation | `invoices`, `invoice_transports` |
| Ventilation 606b | cinq lignes FX/KXN/SX1/PEA/TMR, base, organisme, assuré en centimes | `invoice_lines`, moteur tarifaire serveur |
| Signature transporteur | lieu/date et tracé manuel propre à la facture | actif privé lié à `invoices`, jamais signature permanente de société |
| Aperçu | version 606b, statut, page principale et annexes | `b2_invoice_snapshots`, `invoice_documents`, URL signée courte |

## Types de présentation ajoutés

- `B2FormTemplateDescriptor.current` fixe l'affichage à `606b-09/2025` et
  documente les 278 champs canoniques. Le SHA-256 reste contrôlé côté moteur.
- `PrototypeB2PricingLine` expose `baseCents`, `organismeCents` et
  `insuredCents`; l'interface vérifie toujours
  `baseCents = organismeCents + insuredCents`.
- `PrototypeSignatureCapture` retient les tracés pendant la session. Claude doit
  les convertir en actif privé, puis ne renvoyer à l'iPhone que les métadonnées
  nécessaires et une URL autorisée.
- `PrototypeB2Issue` porte désormais `module` et `fieldKey`; les valeurs doivent
  être remplacées par le contrat `B2ValidationIssue` retourné par
  `b2_invoice_readiness()`.

## Annexes et document

- zéro annexe jusqu'à deux trajets ;
- à partir du troisième trajet, grouper les trajets supplémentaires par dix ;
- `documentPageCount = 1 + annexSheetCount` ;
- l'interface répète visuellement la page d'annexe officielle, mais ne remplit
  aucun champ ;
- le backend remplit l'AcroForm, contrôle `/V`, widgets et apparences, puis
  aplatit et stocke le document final.

## Communication obligatoire

```text
SwiftUI
  -> repository métier
  -> Supabase sous RLS
  -> b2_invoice_readiness
  -> correction dans le module source
  -> B2InvoiceSnapshot immuable
  -> moteur tarifaire en centimes
  -> remplissage AcroForm
  -> contrôle logique et visuel
  -> PDF aplati en stockage privé
  -> lot B2/SEFi
  -> retours NOEMIE
```

## Critères de branchement

- Aucun `View` ne lit directement Supabase et aucun DTO ne dépend d'un type
  `Prototype*`.
- Les informations Structure sont préremplies et verrouillées en facturation.
- Une correction ouvre le module source et conserve le brouillon serveur.
- Les signatures patient, cachet de société et signature transporteur restent
  trois actifs distincts.
- La validation et les calculs finaux ne sont jamais décidés par l'iPhone.
- NIR, signatures et PDF complets ne figurent dans aucun log.
