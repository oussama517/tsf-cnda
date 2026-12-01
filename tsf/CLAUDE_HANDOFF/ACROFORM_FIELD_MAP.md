# Contrat AcroForm 606b-09/2025

## Modèle canonique

- Source : `/Users/oussamaolt/Downloads/Facture_B2_AcroForm_remplissable.pdf`
- SHA-256 : `81ca9ad768cab7e89397511a60127aada684404caebfa44933b32cb40153f916`
- Deux pages A4 : page 1 portrait, page 2 paysage, 278 champs canoniques.
- Page 1 : 93 widgets. Page 2 : 185 widgets.
- Chaque widget possède une apparence `/AP /N`.
- Tous les boutons utilisent `/Off` et `/Yes` comme états d'apparence.

Le fichier statique actuellement présent dans
`TSF/Resources/Forms/606b-09-2025.pdf` n'est pas ce modèle : son empreinte est
`b14dd5ca1afb85c32fabbdfdc8b76c06ba3946f67e12e2c18fdae906710c2ad7` et
`pdfinfo` indique `Form: none`. Le remplacer par le modèle canonique dans une
tranche dédiée et vérifier l'empreinte après copie.

## Page 1 - facture principale

### Document et destinataire

`volet_organisme`, `volet_assure`, `volet_taxi`, `date_facture`,
`numero_facture`, `teletransmission_b2_sefi`.

Source : `B2InvoiceSnapshot.document` et numérotation atomique par société. Un
seul volet est actif. `teletransmission_b2_sefi` est coché pour B2 ou SEFi selon
la règle validée avec le métier ; ne pas déduire sa sémantique du seul nom.

### Bénéficiaire, assuré et accident

`beneficiaire_nom_prenoms`, `beneficiaire_immatriculation`,
`beneficiaire_date_naissance`, `centre_paiement_nom_numero`,
`assure_nom_prenoms`, `assure_immatriculation`, `accident_tiers_non`,
`accident_tiers_oui`, `accident_date`.

Source : `B2BeneficiarySnapshot` et `B2InsuredSnapshot`. Les cases accident sont
mutuellement exclusives et la date est vide lorsque la réponse est non.

### Prescription et prescripteur

`prescripteur_nom_prenoms`, `prescripteur_numero_am`,
`prescripteur_numero_rpps`, `structure_raison_sociale`,
`structure_identifiant`, `prescription_en_ligne_numero`.

Source : `B2PrescriptionSnapshot`. `structure_identifiant` contient la valeur et
le type AM, FINESS ou SIRET selon le format attendu par le formulaire.

### Aller, retour et transports multiples

Champ général : `transports_multiples`.

Entête aller : `aller_date`, `aller_depart_heure_adresse_insee_finess`,
`aller_arrivee_heure_adresse_insee_finess`.

Entête retour : `retour_date`, `retour_depart_heure_adresse_insee_finess`,
`retour_arrivee_heure_adresse_insee_finess`.

Pour chacun des préfixes `aller` et `retour`, les suffixes sont :

`majoration`, `nb_patients`, `trajet_seul_30km`,
`abattement_transport_partage`, `distance_km`, `conducteur`,
`immatriculation_vehicule`, `numero_ads`,
`trajet_vide_hospitalisation`, `tarif_km`, `supplement_local`,
`numero_telepeage`, `peage`, `tpmr`.

Source : deux `B2TripLineSnapshot` au maximum sur la page principale. Les champs
composites heure/adresse/INSEE/FINESS sont formatés par un composant pur et
testé ; aucune vue SwiftUI ne construit ces chaînes.

### Tarification et paiement

`detail_supplements_locaux`, `nombre_total_trajets`, `forfait_fx1`,
`forfait_fx2`, `taux_prise_en_charge`.

Pour chacune des composantes `forfait`, `tarif_kilometrique`,
`supplement_local`, `peage`, `tpmr`, les colonnes sont :

`depense_reelle`, `part_organisme`, `part_assure`.

Totaux et paiement : `montant_total_facture`, `montant_total_organisme`,
`montant_total_assure`, `dispense_avance_totale`,
`dispense_avance_partielle`, `paiement_direct`.

Source : `B2PricingSnapshot`, exclusivement en centimes. FX1 et FX2 sont
mutuellement exclusifs. Les totaux se déduisent des lignes et vérifient, pour
chaque ligne et au total, `dépense réelle = organisme + assuré`.

### Entreprise et attestations

Entreprise : `entreprise_raison_sociale`, `entreprise_adresse`,
`entreprise_fait_a`, `entreprise_date`, `entreprise_identifiant`,
`entreprise_signature`.

Patient : `refus_transport_partage`, `attestation_fait_a`,
`attestation_date`, `attestation_signature`, `impossibilite_signer`.

Source : `B2CompanySnapshot` et `B2AttestationSnapshot`. La signature entreprise
est recueillie manuellement pour chaque facture. Elle est distincte de
l'attestation du patient et ne provient pas d'une signature automatique du
profil société.

## Page 2 - annexe

### Entête et pied de feuillet

Entête : `annexe_numero_facture`, `annexe_feuillet_numero`,
`annexe_immatriculation`, `annexe_personne_transportee`,
`annexe_assure_nom_prenoms`, `annexe_entreprise_numero_am`,
`annexe_entreprise_cachet`.

Pied : `annexe_detail_supplements_locaux`, `annexe_subrogation`,
`annexe_refus_transport_partage`, `annexe_attestation`, `annexe_fait_a`,
`annexe_date`, `annexe_signature`, `annexe_impossibilite_signer`.

### Dix lignes répétées

Pour chaque index `N` de 1 à 10, le préfixe est `annexe_trajet_N_` et les 17
suffixes exacts sont :

`date`, `depart`, `arrivee`, `majoration`, `nb_patients`,
`trajet_seul_30km`, `abattement`, `distance_km`, `conducteur`,
`immatriculation`, `numero_ads`, `trajet_vide_hospitalisation`, `tarif_km`,
`supplement_local`, `numero_telepeage`, `peage`, `tpmr`.

Les transports sont ordonnés de manière stable. Un feuillet reçoit au maximum
dix lignes ; au-delà, le moteur clone la page d'annexe, incrémente
`annexe_feuillet_numero` et vide toutes les lignes inutilisées. La case
`transports_multiples` et le nombre de feuillets sont dérivés, jamais saisis.

## Pipeline de rendu obligatoire

1. Construire et valider un `B2InvoiceSnapshot` sans accès aux vues.
2. Ouvrir une copie du modèle dont l'empreinte est autorisée.
3. Énumérer l'arbre `/AcroForm/Fields` et tous les widgets, en suivant
   `/Parent` et `/Kids`; refuser les champs absents, dupliqués sans relation ou
   inattendus selon la politique de version.
4. Remplir toutes les pages avec `auto_regenerate=false`; ne pas utiliser
   `/NeedAppearances` comme preuve de réussite.
5. Rouvrir la copie interactive et vérifier chaque `/V` canonique, chaque valeur
   effective de widget et chaque apparence `/AP /N` non vide.
6. Conserver cette copie uniquement si le workflow de révision le nécessite.
7. Pour le document validé, peindre les apparences, supprimer tous les widgets
   et retirer l'arbre `/AcroForm`.
8. Rouvrir le PDF final : exiger zéro widget et aucun `/AcroForm`, puis rendre
   chaque page en image pour contrôler coupures, alignements et lisibilité.
9. Stocker le PDF aplati, son SHA-256, le nombre de pages, la version du modèle
   et l'identifiant de l'instantané immuable.

## Interdictions

- Ne jamais remplir le modèle depuis un `View`, un `Binding` ou un store UI.
- Ne jamais recopier les données personnelles du PDF d'exemple dans un test.
- Ne jamais journaliser NIR, informations médicales, signatures ou PDF.
- Ne jamais modifier silencieusement un PDF validé ou télétransmis.
- Ne pas appeler `reattach_fields()` sans avoir prouvé qu'un widget est
  réellement orphelin et qu'aucun champ canonique homonyme distinct n'existe.
