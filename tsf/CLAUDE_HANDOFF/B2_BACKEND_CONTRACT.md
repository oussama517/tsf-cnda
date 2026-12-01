# Contrat backend de la facture B2

## Frontière de responsabilité

SwiftUI collecte et affiche. Le backend valide, calcule, fige et rend. Le
workflow en mémoire de `PrototypeWorkflowStore` est un contrat d'interface à
brancher progressivement ; il ne doit jamais être sérialisé tel quel ni devenir
la source de vérité de la facture.

## Instantané immuable

`B2InvoiceSnapshot` contient au minimum :

- `snapshotID`, `invoiceID`, `companyID`, `formVersion`, `templateSHA256` ;
- `createdAt`, `invoiceNumber`, `invoiceDate`, volet et mode B2/SEFi ;
- `B2CompanySnapshot` : raison sociale, adresse, numéro AM, lieu et date ;
- `B2BeneficiarySnapshot` : identité, NIR, naissance, centre payeur ;
- `B2InsuredSnapshot` : bénéficiaire lui-même ou identité/NIR de l'assuré ;
- accident tiers et date éventuelle ;
- `B2PrescriptionSnapshot` : prescripteur, AM, RPPS, structure, type et valeur
  d'identifiant, numéro de prescription en ligne et données de prise en charge ;
- `[B2TripLineSnapshot]` ordonné : dates/heures, lieux, codes, convention,
  conducteur, véhicule, ADS, distance et frais ;
- `B2PricingSnapshot` : FX1/FX2, taux et cinq lignes FX/KXN/SX1/PEA/TMR avec
  dépense réelle, part organisme et part assuré en centimes ;
- `B2AttestationSnapshot` : refus partagé, attestation patient, impossibilité de
  signer, signature patient, signature transporteur, lieux et dates ;
- empreintes des actifs de signature/cachet utilisés, jamais leur URL publique ;
- liens de traçabilité vers le barème, la PEC+, le lot B2/SEFi et NOEMIE.

L'instantané ne contient aucun flottant financier. Les tableaux sont ordonnés
de manière stable et les dates sont sérialisées avec un fuseau explicite.

## Validation de complétude

Le validateur renvoie une collection ordonnée de problèmes :

```text
B2ValidationIssue
  code            identifiant stable et traduisible
  sourceModule    company | patient | prescription | transport | invoice
  sourceID        UUID de la fiche à ouvrir, nullable uniquement pour company
  fieldKey        clé métier stable, jamais un nom de contrôle SwiftUI
  message         message utilisateur sans donnée sensible
  severity        error | warning
```

Une erreur bloque la validation. Un avertissement demande confirmation selon la
règle métier mais ne modifie jamais silencieusement une valeur. L'interface
ouvre la fiche `sourceModule/sourceID` et conserve le brouillon de facture.

## Commandes attendues

- `invoice_readiness(invoice_id)` : problèmes de complétude, sans mutation.
- `validate_b2_invoice(invoice_id, expected_updated_at)` : transaction atomique
  qui revérifie les droits, les sources, les montants et les signatures, attribue
  le numéro, crée l'instantané et rend la facture immuable.
- `b2_invoice_payload(invoice_id)` : lecture de l'instantané autorisé pour le
  moteur documentaire, jamais assemblage depuis les tables après validation.
- `render_b2_invoice(snapshot_id)` : opération idempotente produisant le PDF
  aplati et ses métadonnées, ou retournant le document déjà produit.
- `signed_invoice_url(invoice_id)` : URL privée à durée limitée, après contrôle
  de la société et du rôle.

Les noms SQL existants peuvent être conservés s'ils fournissent exactement ces
sémantiques ; ne pas créer un doublon de RPC uniquement pour suivre ce document.

## Règles de calcul

- Toutes les sommes sont en centimes entiers.
- Pour chaque ligne : `base = organisme + assuré`.
- Les totaux sont la somme des lignes, jamais des valeurs saisies séparément.
- Le taux de prise en charge et le barème appliqué sont figés dans l'instantané.
- Le nombre de trajets, la case transports multiples et les feuillets d'annexe
  sont dérivés de la liste de transports ordonnée.
- Une facture validée n'est pas réécrite. Une correction produit la révision ou
  l'avoir défini par le moteur métier.

## Stockage documentaire

- Chemin privé préfixé par `company_id` et protégé par RLS/Storage policies.
- Métadonnées : `snapshot_id`, `form_version`, `template_sha256`,
  `document_sha256`, `page_count`, `storage_path`, `created_at`.
- URL signée courte, jamais stockée comme référence durable.
- Aucun NIR, contenu de signature ou PDF complet dans les logs et traces.
- Un lot envoyé référence le document immuable existant ; il ne déclenche pas
  une régénération avec les données courantes.

## Intégration iOS

Le repository distant expose des DTO `Codable` séparés des modèles SwiftData et
des brouillons UI. Il fournit : readiness, validation, état de génération,
métadonnées du document et URL temporaire. Le téléchargement, partage et
impression remplacent ensuite les actions simulées de
`PrototypeInvoicePDFView`, sans changer la navigation existante.
