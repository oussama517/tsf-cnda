# Facture B2 obligatoire - formulaire 606b-09/2025

## Exigence produit

La facture fournie est le modèle obligatoire de tous les transports en taxi
conventionné. Une fois le transport terminé, TSF doit pouvoir la préremplir puis
la compléter automatiquement avec les informations collectées depuis la
création du patient jusqu'à la télétransmission.

Le modèle visuel reste toujours le même. Seules les données de la société, du
patient, de l'assuré, de la prescription, du transport, de la tarification et de
la télétransmission changent.

## Origine des données

### Données transporteur fixes

Les informations suivantes proviennent de la société associée au compte et ne
doivent pas être ressaisies pour chaque facture :

- raison sociale et adresse de l'entreprise de taxi ;
- identifiant de facturation / numéro AM ;
- paramètres B2 ou SEFi ;
- ville de signature par défaut ;
- cachet configuré de l'entreprise ;
- règles tarifaires et paramètres conventionnels propres à la structure.

Elles sont modifiables uniquement depuis Structure ou Administration par un
utilisateur autorisé. Une facture validée conserve un instantané de ces valeurs,
même si la société les modifie ensuite.

La signature du transporteur n'est pas appliquée automatiquement depuis le
profil : l'utilisateur la trace manuellement pour chaque facture. Elle reste
distincte de la signature ou de l'impossibilité de signer du patient.

Le conducteur, l'immatriculation du véhicule et le numéro ADS restent liés au
transport sélectionné : ils ne sont pas supposés identiques pour tous les
trajets.

### Patient et assuré

Alimenter automatiquement :

- noms, prénoms, nom de naissance éventuel ;
- NIR / numéro d'immatriculation et date de naissance ;
- assuré différent du bénéficiaire, le cas échéant ;
- centre de paiement ou section mutualiste ;
- accident causé par un tiers et date de l'accident.

### Prescription

Alimenter :

- prescripteur, numéro AM et RPPS ;
- raison sociale et identifiant AM, FINESS ou SIRET de sa structure ;
- numéro de prescription en ligne ;
- caisse, mutuelle, exonération, taux de prise en charge et informations PEC+.

### Transport

Chaque ligne aller ou retour reçoit :

- date et heure de départ et d'arrivée ;
- adresses, codes INSEE et FINESS géographiques ;
- majoration, nombre de patients et indicateur trajet seul ;
- abattement de transport partagé ;
- distance, conducteur, véhicule et numéro ADS ;
- retour à vide lié à une hospitalisation ;
- tarif kilométrique, suppléments locaux, télépéage, péage et TPMR.

La page principale contient l'aller et le retour. Pour des transports multiples,
cocher la case correspondante et générer automatiquement l'annexe. Ajouter des
feuillets supplémentaires si plus de dix trajets doivent être détaillés.

### Tarification et paiement

Calculer en centimes entiers :

- nombre total de trajets facturés ;
- forfait FX1 ou FX2 ;
- tarif kilométrique KXN ;
- supplément local SX1 ;
- péage PEA et TPMR/TMR ;
- dépense réelle / base de remboursement ;
- part organisme obligatoire et part assuré ;
- montant total, dispense d'avance totale ou partielle et paiement direct.

### Signature et télétransmission

Compléter l'attestation, la date, le lieu, la signature ou l'impossibilité de
signer. Affecter un numéro de facture unique par société. Après validation,
conserver le PDF produit, son empreinte, la version du modèle `606b-09/2025`, les
données sources figées et les liens vers le lot B2/SEFi et les retours NOEMIE.

## Cycle de vie

1. Patient : collecter et valider l'identité et les droits.
2. Prescription : compléter prescripteur, caisse, mutuelle et prise en charge.
3. Transport : enrichir le brouillon au fur et à mesure de la saisie.
4. Fin du transport : contrôler les champs obligatoires et la signature.
5. Préfacturation : agréger un ou plusieurs transports compatibles.
6. Validation : figer un instantané métier et attribuer le numéro de facture.
7. Génération : appliquer les données sur le fond PDF officiel et créer les
   annexes nécessaires.
8. Télétransmission : rattacher facture, lot, accusés et retours NOEMIE sans
   modifier rétroactivement le document validé.

Une correction post-validation doit produire une révision ou un avoir selon la
règle métier retenue ; elle ne doit jamais modifier silencieusement le PDF déjà
télétransmis.

## Architecture attendue

- Conserver le PDF officiel comme ressource immuable versionnée par référence de
  formulaire.
- Utiliser le modèle AcroForm canonique décrit dans `SOURCE_REFERENCES.md` et le
  mapping de `ACROFORM_FIELD_MAP.md`. Ne plus utiliser de placement par
  coordonnées comme chemin nominal.
- Avant remplissage, vérifier l'empreinte du modèle, les 278 champs canoniques,
  les 278 widgets, leurs relations `/Parent`/`/Kids` et les apparences `/AP /N`.
- Produire une copie AcroForm de travail, contrôler les valeurs `/V` canoniques
  et effectives de chaque widget, puis aplatir le document final validé. Après
  aplatissement, il ne doit rester ni widget ni arbre `/AcroForm`.
- Construire un `B2InvoiceSnapshot` complet côté métier avant rendu. Le moteur
  PDF ne doit pas aller chercher lui-même des données dans les vues.
- Stocker les documents dans un emplacement privé par société avec RLS et URL
  signée à durée limitée.
- Ne jamais journaliser NIR, données médicales, signatures ou PDF complets.
- Le bouton Télétransmettre reste simulé tant que le connecteur officiel n'est
  pas disponible, mais le statut et la traçabilité doivent être réels.

## Contrat des interfaces SwiftUI

Les interfaces de collecte et de contrôle sont déjà présentes dans le workflow
prototype : profil B2 Structure, assuré distinct, identifiants prescripteur,
champs transport réglementaires, ventilation de paiement, contrôle des sources,
signatures patient/transporteur et aperçu avec zoom. Ces valeurs sont encore en
mémoire dans `PrototypeWorkflowStore` et constituent le contrat de présentation,
pas une nouvelle source de vérité.

Claude doit remplacer progressivement ces valeurs par les repositories et
l'instantané backend sans redessiner la navigation. Une correction depuis la
préfacturation ouvre la fiche source concernée ; les champs d'identité restent
verrouillés dans la facture elle-même et le brouillon est conservé.

## Écarts actuels à combler

Le schéma actuel ne suffit pas pour remplir le 606b. Il manque notamment les
données détaillées de l'assuré, l'accident tiers, les identifiants du
prescripteur, les codes géographiques, le conducteur/véhicule/ADS, les lignes de
tarification, la ventilation des paiements, les signatures, l'instantané de
facture et le stockage documentaire. Ajouter ces éléments par migrations
incrémentales, sans supprimer les tables ni les données existantes.

## Critères d'acceptation

- Une facture validée peut être régénérée à l'identique depuis son instantané.
- Aucun champ transporteur fixe n'est redemandé pendant la facturation.
- Toute donnée manquante renvoie vers la fiche source concernée sans perdre le
  brouillon.
- Les totaux et parts se recoupent exactement en centimes.
- Le PDF principal et chaque annexe restent lisibles, alignés et conformes au
  fond fourni.
- Les documents d'une société sont inaccessibles aux autres sociétés.
- Le parcours va du patient à la télétransmission sans ressaisie inutile.
