# Backend Supabase et moteurs métier

## Architecture cible

Utiliser :

- Supabase Auth pour les comptes et les sessions ;
- PostgreSQL pour les données métier ;
- Row Level Security pour l’isolation multi-société ;
- migrations SQL versionnées ;
- Edge Function ou fonction PostgreSQL sécurisée pour l’inscription atomique ;
- SwiftData comme cache local ;
- DTO `Codable` séparés des modèles SwiftData ;
- repositories injectables afin de choisir local, distant ou synchronisé.

Les dépendances doivent suivre ce flux :

```text
Vues SwiftUI
    → AppStore / moteurs métier
        → protocoles Repository
            → Supabase repositories
            → SwiftData repositories/cache
```

## Schéma minimal

### Authentification et structure

- `companies`
  - `id uuid primary key`
  - `name text`
  - `siret text unique`
  - `address text`
  - `postal_code text`
  - `city text`
  - `created_at timestamptz`
  - `updated_at timestamptz`
- `profiles`
  - `id uuid primary key references auth.users(id)`
  - `company_id uuid references companies(id)`
  - `username text unique null`
  - `first_name text`
  - `last_name text`
  - `phone text`
  - `role text` parmi `admin`, `manager`, `driver`
  - dates de création et modification
- `company_activities`
  - clé composite `company_id`, `activity`
  - activité parmi `taxi`, `ambulance`, `vsl`

### Métier

- `patients`
- `transport_jobs`
- `shared_transport_groups`
- `invoices`
- `transmission_batches`
- table de liaison entre lots et factures
- `noemie_returns`

Toutes les tables métier doivent posséder un `company_id`, des contraintes cohérentes, des clés étrangères, les index utiles et des dates de création/modification.

## Sécurité RLS

Créer une fonction SQL stable qui retrouve la société de l’utilisateur courant à partir de `auth.uid()`. Les politiques doivent vérifier cette société pour chaque lecture et mutation.

Exigences :

- un utilisateur ne voit que sa société ;
- un utilisateur ne peut pas se rattacher à une autre société ;
- seul un `admin` peut changer les rôles et les paramètres sensibles ;
- les policies existent pour `SELECT`, `INSERT`, `UPDATE` et `DELETE` ;
- les fonctions `security definer` fixent explicitement leur `search_path` ;
- les accès anonymes aux données métier sont refusés ;
- les tests prouvent qu’un utilisateur de la société A ne peut ni lire ni modifier la société B.

## Inscription atomique

Créer un flux serveur qui :

1. crée ou valide l’utilisateur Auth ;
2. vérifie l’unicité du SIRET ;
3. crée la société ;
4. crée le profil administrateur ;
5. ajoute les activités ;
6. annule l’ensemble en cas d’erreur métier.

L’application doit traduire proprement les erreurs `duplicate_email`, `duplicate_siret`, validation et indisponibilité réseau vers les champs SwiftUI actuels.

## Moteur d’authentification

- inscription par e-mail et mot de passe ;
- connexion Supabase ;
- restauration et rafraîchissement de session ;
- déconnexion sans effacer les données métier du serveur ;
- mot de passe oublié via le flux sécurisé Supabase ;
- login court `demo` facultatif, résolu côté serveur ou dans une configuration de développement ;
- aucune journalisation de mot de passe ou de jeton.

## Moteur de transport

- statuts explicites et validés ;
- validation des dates, patient, adresses et type Taxi/Ambulance/VSL ;
- agenda dérivé des missions ;
- prise en charge des transports partagés ;
- aucune modification concurrente silencieuse : utiliser `updated_at` ou une stratégie de version.

## Moteur de prescriptions

- prescription liée à une mission ou modélisée séparément si les besoins l’exigent ;
- états `valide`, `a_completer`, `expire_bientot`, `expiree` ;
- calcul déterministe de l’expiration ;
- conservation de l’historique des changements importants.

## Moteur de facturation

- montants stockés en centimes entiers, jamais en nombres flottants côté serveur ;
- états contrôlés : brouillon, à facturer, envoyée, payée, rejetée, annulée ;
- factures libres et factures liées à un transport ;
- numérotation unique par société ;
- transitions de statut validées côté serveur ;
- agrégats financiers calculés uniquement sur la société connectée.

## Télétransmissions et NOEMIE

Cette première phase reste un moteur de simulation, sans envoi réel aux organismes :

- créer des lots à partir de factures éligibles ;
- empêcher la présence d’une même facture dans plusieurs lots actifs ;
- simuler les états préparé, envoyé, accepté ou rejeté ;
- associer les retours NOEMIE aux lots et factures ;
- rendre les opérations idempotentes ;
- prévoir une interface qui pourra accueillir plus tard un connecteur réglementaire réel.

## Moteur documentaire B2

La facture taxi conventionné `606b-09/2025` est obligatoire pour le parcours
décrit par l'utilisateur. Lire intégralement `MANDATORY_B2_INVOICE.md` avant de
modifier le schéma de facturation.

- agréger les données société, patient, assuré, prescription, transport et
  tarification sans ressaisie ;
- exposer un validateur de complétude avec, pour chaque erreur, le module et
  l'identifiant de la fiche source à ouvrir depuis SwiftUI ;
- figer un instantané lors de la validation ;
- remplir les 278 champs du modèle AcroForm selon
  `ACROFORM_FIELD_MAP.md`, générer la facture principale et les annexes par
  groupes de dix transports ;
- vérifier les valeurs canoniques, les widgets et leurs apparences avant
  d'aplatir le document final ;
- conserver version, empreinte et traçabilité du document ;
- rattacher ensuite la facture aux lots et retours NOEMIE ;
- isoler strictement les documents par société.

Le contrat backend minimal est un `B2InvoiceSnapshot` immuable composé de
`B2CompanySnapshot`, `B2BeneficiarySnapshot`, `B2InsuredSnapshot`,
`B2PrescriptionSnapshot`, `[B2TripLineSnapshot]`, `B2PricingSnapshot` et
`B2AttestationSnapshot`. Les montants de chaque ligne sont exprimés en centimes.
Le moteur PDF reçoit seulement cet instantané et la version du modèle ; il ne
lit jamais les vues ni `PrototypeWorkflowStore`.

Les interfaces SwiftUI nécessaires existent déjà et restent sous la
responsabilité frontend. Claude prend en charge le schéma, les migrations, les
repositories, les calculs, l'instantané, le stockage privé et le moteur PDF,
sans redessiner la navigation ni remplacer les écrans par des formulaires
backend ad hoc.

## Moteur du tableau de bord

Créer une requête ou RPC sécurisée qui calcule :

- transports aujourd’hui ;
- transports à venir ;
- factures à facturer ;
- factures rejetées.

Les fuseaux horaires doivent être traités explicitement. La journée métier doit utiliser le fuseau de la société, avec `Europe/Paris` comme valeur initiale.

## Synchronisation SwiftData

Phase initiale : Supabase est la source de vérité quand le réseau est disponible et SwiftData sert de cache de lecture.

- ajouter `remoteID`, `updatedAt` et un état de synchronisation aux modèles locaux si nécessaire ;
- effectuer des upserts idempotents ;
- ne jamais remplacer des données plus récentes par un cache ancien ;
- afficher les données mises en cache hors ligne ;
- mettre les mutations hors ligne en file seulement après définition d’une stratégie de conflit explicite ;
- ne pas synchroniser les mots de passe ni les jetons dans SwiftData.

## Configuration

Les seules valeurs publiques attendues côté iOS sont :

- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`

Fournir des configurations Development et Production. Les vraies valeurs ne doivent pas être versionnées.
