# Spécification fonctionnelle extraite de la nouvelle vidéo

## But

Reproduire sous l'identité TSF les fonctions observées, sans copier le logo, la
marque ni les données personnelles de l'application filmée. La vidéo complète
le parcours TSF existant ; elle ne demande pas de supprimer les écrans déjà
validés.

## Parcours observé

1. Ouverture du menu latéral et navigation vers Patients.
2. Liste des patients avec ajout, scan, recherche et actions rapides.
3. Sélection d'un patient puis chargement de ses prescriptions.
4. Consultation d'une prescription et de ses paramètres de prise en charge.
5. Interrogation PEC+ simulée avec identifiant, mot de passe, œil et proposition
   biométrique iOS.
6. Intégration du retour PEC+ dans la prescription.
7. Consultation et sélection de transports aller/retour.
8. Validation des champs transport, modification et duplication.
9. Création d'une facture temporaire depuis les transports sélectionnés.
10. Contrôle des paiements, du transport et de la tarification.
11. Validation, aperçu PDF de deux pages et retour à la liste des factures.
12. Suppression d'une facture avec confirmation.

## Patients et prescriptions

- Patients : liste, recherche par identité ou identifiant, ajout, scan simulé et
  actions rapides.
- Prescription : numéro, date, patient, prescripteur, structure, caisse,
  mutuelle, taux et nombre de transports.
- Cas et indicateurs visibles : article 115, patient direct, série, longue
  distance, hospitalisation, dialyse et autre cas.
- Sélecteur de prescription avec filtres, recherche, chargement, état vide et
  erreur récupérable.

## PEC+

- Identifiant et mot de passe non persistés, contrôle œil et authentification
  biométrique simulée.
- Retour structuré : situation particulière, tiers payant AMO/AMC, nature
  d'assurance, dates de droits ou maternité, régime, organisme, centre de
  gestion et taux de prise en charge.
- `Intégrer` copie les données dans le brouillon de prescription et affiche une
  confirmation explicite.
- Aucun écran ne doit prétendre contacter réellement PEC+ tant que le connecteur
  réglementaire et ses habilitations ne sont pas disponibles.

## Transports

- Liste chronologique avec recherche, filtres, création et sélection multiple.
- Carte : aller/retour, heure, patient, destination, montant et statut
  `Facturé`, `Non signé` ou `Signé`.
- Actions : modifier, dupliquer, signer, facturer et supprimer selon le statut.
- Saisie : patient, prescription, sens, chauffeur, véhicule, dates et heures,
  adresses, sites connus, codes géographiques, forfait, distance, nombre de
  patients, transport partagé, trajet seul, retour à vide, suppléments, péage
  et TPMR.
- Afficher les erreurs près des champs obligatoires et conserver les autres
  valeurs. Un transport effectué verrouille les données qui ne peuvent plus
  être modifiées sans procédure de correction explicite.

## Facturation et documents

- Liste des factures avec recherche, numéro, patient, date, total, solde et
  statut de télétransmission.
- Facture temporaire alimentée depuis la prescription et les transports
  sélectionnés.
- Blocs de contrôle : paiements, transport et tarification.
- Recalculer le total, la part organisme obligatoire et la part assuré à partir
  de montants en centimes.
- Valider la facture puis produire le modèle B2 obligatoire décrit dans
  `MANDATORY_B2_INVOICE.md`.
- Aperçu de la facture et de son annexe avec pagination, zoom, partage et choix
  d'impression.
- Toute suppression nécessite une confirmation et doit respecter les règles de
  statut métier définies côté serveur.

## Règle d'intégration

Avant de développer, produire une matrice :

`fonction vidéo -> vue SwiftUI -> moteur -> repository -> table/RPC -> test`.

Réutiliser les composants existants et remplacer progressivement les données de
`PrototypeWorkflowStore` par les repositories. Ne pas réécrire tout le projet en
une seule passe.

