# Backend Supabase — TSF

Infrastructure locale de la phase 1 : schéma versionné, Row Level Security,
inscription atomique, moteurs métier et tests backend.

L'application iOS n'est **pas** modifiée par cette phase. Les repositories
SwiftData restent la seule implémentation active ; le branchement réseau est
l'objet de la phase 3.

## Ce que contient ce dossier

| Chemin | Rôle |
|---|---|
| `config.toml` | Configuration de la CLI Supabase (ports, Auth, schémas exposés) |
| `migrations/` | Migrations versionnées, appliquées dans l'ordre des noms |
| `rollback/` | Un miroir par migration — voir `rollback/README.md` |
| `seed.sql` | Jeu de démonstration de la société A (8 / 3 / 5 / 1) |
| `local/` | **Développement uniquement** : shims `auth` et `storage`, pose du mot de passe démo |
| `tests/` | Tests backend, sans dépendance externe |
| `scripts/` | `db_reset.sh`, `run_tests.sh` et `set_demo_password.sh` |
| `functions/` | Fonctions Edge. `teletransmission/` porte les clients SMTP et POP3 — **écrits, jamais exécutés** : les paramètres CNDA manquent. Voir son README. |

## Deux façons de faire tourner ce backend

### A. Avec la CLI Supabase (cible, nécessite Docker)

C'est le mode de référence, mais Docker et la CLI Supabase ne sont pas installés
sur la machine de développement actuelle. Installation :

```bash
brew tap supabase/tap && brew install supabase
```

Docker Desktop (ou `colima start`) doit tourner. Ensuite :

```bash
supabase start
supabase db reset
supabase stop
```

`supabase start` seul NE SUFFIT PAS sur une pile déjà démarrée un jour : il
rouvre le volume Docker existant sans rejouer les migrations. C'est
`supabase db reset` qui reconstruit la base depuis `migrations/` puis
`seed.sql` — et qui DÉTRUIT ce qu'elle contenait.

Les comptes de seed sont créés **sans mot de passe** ; le poser ensuite :

```bash
TSF_DEMO_PASSWORD='...' ./supabase/scripts/set_demo_password.sh
```

Ce script existe parce que la ligne de commande équivalente a fait perdre du
temps deux fois, pour deux raisons distinctes et invisibles à la lecture :

* `supabase status -o env` entoure ses valeurs de GUILLEMETS. Un `cut -d= -f2-`
  les conserve, et psql prend alors `"postgresql://…"` pour un NOM DE BASE :
  « database ""postgresql://…"" does not exist ».
* `TSF_DEMO_PASSWORD=… psql … "$TSF_DEMO_PASSWORD"` sur UNE SEULE LIGNE ne
  marche pas. Le préfixe ne vaut que pour le processus lancé, alors que la
  variable est développée par le shell AVANT de le lancer : psql reçoit une
  chaîne vide, et le script SQL refuse un mot de passe vide.

Un script n'a ni l'un ni l'autre problème. `db_reset.sh` non plus, pour la même
raison : il lit la variable dans son propre environnement.

Il doit poser le mot de passe sur **deux** comptes — `demo@tsf.fr` et
`cnda@tsf.fr`. S'il n'en annonce qu'un, le seed n'a pas été appliqué en entier.

Ne **jamais** appliquer `local/00_auth_shim.sql` ni `local/01_storage_shim.sql`
dans ce mode : Supabase fournit déjà les schémas `auth` et `storage`, et les
shims entreraient en conflit avec GoTrue et le service de stockage.

### B. Sur le PostgreSQL local (mode utilisé pour valider la phase 1)

Ne nécessite ni Docker ni la CLI — seulement un PostgreSQL 16 accessible
(`brew services start postgresql@16`). Le shim `local/00_auth_shim.sql`
reconstitue la partie de `auth` dont dépendent les migrations : la table
`auth.users`, les rôles `anon` / `authenticated` / `service_role`, et surtout
`auth.uid()`, reprise à l'identique de Supabase — les policies exercées en test
sont donc exactement celles qui tourneront en production.

`local/01_storage_shim.sql` fait de même pour `storage.buckets` et
`storage.objects`, que trois migrations écrivent pour déclarer les buckets privés
des factures et des signatures. Sans lui, `db_reset.sh` s'interrompait sur
« relation "storage.buckets" does not exist » et laissait les six dernières
migrations inappliquées, sans que rien ne le signale.

```bash
TSF_DEMO_PASSWORD='...' ./supabase/scripts/db_reset.sh   # base tsf_supabase_dev
./supabase/scripts/run_tests.sh                          # base jetable, puis supprimée
```

Ce que ce mode **ne** couvre **pas** : GoTrue (inscription, sessions, JWT,
réinitialisation de mot de passe), PostgREST (exposition HTTP, `api.schemas`) et
le Storage. Tout cela devra être rejoué en mode A avant la mise en production.

## Secrets

Aucun mot de passe, clé ou jeton ne figure dans ce dossier, et le contrôle final
de `run_tests.sh` le vérifie à chaque exécution.

Le mot de passe du compte `demo` arrive par la variable d'environnement
`TSF_DEMO_PASSWORD`. `seed.sql` crée le compte sans secret ;
`local/10_demo_password.sql` le pose séparément. Les scripts échouent
explicitement si la variable est absente, plutôt que de retomber sur une valeur
par défaut.

La clé `service_role` ne doit jamais quitter le serveur ni approcher le projet
iOS. Côté application, seules `SUPABASE_URL` et `SUPABASE_ANON_KEY` sont
attendues — voir `CLAUDE_HANDOFF/.env.example`.

## Décisions structurantes

**La société vient du jeton, jamais du client.** `app.current_company_id()` lit
`auth.uid()` et remonte au profil. Un `company_id` envoyé par l'application est
toujours *comparé*, jamais *utilisé*. Sans session, la fonction renvoie `NULL` et
toutes les policies refusent : la sécurité est fermée par défaut.

**Les clés étrangères sont composites.** Les tables filles référencent
`(id, company_id)` du parent. Une mission ne peut donc pas pointer vers un
patient d'une autre société, même si une policy était un jour mal écrite.

**Les statuts sont des enums ASCII, pas des libellés.** Le prototype stockait
« À venir » ou « À facturer ». Le serveur stocke `planifie`, `a_facturer` : un
contrat stable, indépendant de la langue d'affichage. La traduction vers les
libellés actuels appartient à la couche iOS, et l'interface n'a pas à changer —
`SectionRowView` affiche déjà le statut comme une chaîne opaque.

**Les montants sont des entiers de centimes.** Aucun arrondi flottant ne peut
s'introduire dans un agrégat financier.

**Les états de prescription sont calculés, pas stockés.** Le modèle iOS n'avait
pas de date de validité, l'état était donc figé par le seed.
`public.prescription_state()` le déduit de `valid_until` et `is_complete`, avec
un seuil « expire bientôt » à 30 jours.

**« À venir » se compte par date.** Le prototype comptait un statut parmi les
missions du jour. Le serveur compte les missions planifiées après aujourd'hui,
dans le fuseau de la société (`companies.timezone`, `Europe/Paris` par défaut) —
et non dans celui de l'appareil, comme le faisait `Calendar.current`.

**L'inscription se fait en deux appels.** `auth.signUp()` d'abord, GoTrue hachant
le mot de passe ; puis `public.complete_registration()`, qui crée société, profil
administrateur et activités en une transaction. La fonction est idempotente : un
utilisateur Auth resté sans profil peut toujours terminer son inscription, et un
appel rejoué ne duplique rien.

**Le login court est résolu côté serveur.** `public.email_for_username()` traduit
« demo » en « demo@tsf.fr » avant le `signIn`. Elle est nécessairement ouverte à
`anon` : c'est une surface d'énumération des pseudonymes, assumée et à contenir
par du rate limiting applicatif en phase 3.

**Une facture ne peut pas être dans deux lots actifs.** Garanti par un index
partiel unique, pas par un contrôle applicatif — un index ne souffre pas des
accès concurrents. Un lot rejeté relâche ses factures.

## Tests

`scripts/run_tests.sh` crée une base jetable, applique shim → migrations → seed
→ fixtures, exécute les tests puis supprime la base. Un `ASSERT` en échec
interrompt `psql`, qui interrompt le script : le code de sortie est exploitable
en CI.

Pas de pgTAP : il n'est ni installé ici ni présent dans l'image Supabase par
défaut. Les assertions PL/pgSQL suffisent et n'ajoutent aucune dépendance.

Les tests prennent explicitement le rôle `authenticated` et renseignent
`request.jwt.claims`, ce que fait PostgREST en production. **Sans `set role`, les
requêtes s'exécutent en tant que propriétaire et contournent la RLS** : un test
écrit sans cette précaution serait silencieusement faux.

| Fichier | Ce qui est prouvé |
|---|---|
| `01_seed_idempotent.sql` | Rejouer le seed ne crée aucun doublon |
| `02_registration.sql` | Doublons e-mail et SIRET refusés, normalisation, atomicité, idempotence |
| `03_rls_isolation.sql` | La société A est invisible et immuable depuis la société B, dans les deux sens |
| `04_roles.sql` | Un chauffeur ne modifie ni la structure ni les rôles ; un rattachement de société est immuable |
| `05_dashboard.sql` | 8 / 3 / 5 / 1, cloisonnement par société, rien sans session, fuseau de la société |
| `06_invoices.sql` | Transitions invalides refusées, numérotation par société, montants entiers |
| `07_transmissions.sql` | Lots idempotents, double affectation impossible, cycle de vie, retours NOEMIE idempotents |
| `08_anon_denied.sql` | Aucun accès anonyme, sauf la résolution de login documentée |
| `09_b2_referentials.sql` | Isolation des référentiels B2, forme et unicité du NIR sans fuite, barème sans chevauchement, écriture du barème réservée aux admins |
| `10_b2_invoice.sql` | Complétude contrôlée champ par champ, figement idempotent, facture validée immuable, annexe déduite, totaux dérivés |
| `11_b2_documents.sql` | Document réservé aux factures validées, chemin cadré par société, écriture directe impossible |
| `12_cnda_conformity.sql` | Traçabilité du barème, cas non passants, structure du flux B2 |
| `13_signatures.sql` | Attestations de transport et signature du transporteur |
| `14_pricing_and_b2_flow.sql` | Moteur tarifaire, actes traceurs, fichier B2 complet |
| `15_b2_invoice_draft.sql` | Brouillon de facture 606b construit depuis la saisie |
| `16_health_funds_and_mutuals.sql` | Acheminement résolu par le référentiel de caisses, repli documenté |
| `17_cnda_referential.sql` | Mémento du cahier de test CNDA : identifiants, ADS, prescripteur, bénéficiaires, isolation des deux sociétés |
| `18_amc_grande_ville_supplements.sql` | Ventilation ternaire AMO / complémentaire / assuré, forfait Grande Ville non forçable, suppléments multiples, zones 113-114 et total AMC du flux |
| `19_non_passing_cases.sql` | Les trois cas non passants échouent avec un message lisible, et les cas passants multi-trajets ne sont pas touchés |
| `20_returns_and_technical_test.sql` | Fichier du test technique (émetteur falsifié, fichier authentique préservé), journal des retours immuable, rattachement au lot, contrôle avant dépôt |
| `21_traceability_and_test_plan.sql` | Données du § 2.7 et leur historique de 27 mois, impossibilité de modifier l'historisé, colonnes du plan de tests personnalisé |
| `22_b2_preflight.sql` | Contrôle du fichier avant envoi : largeur, ordre des types, totaux déclarés, identité du logiciel, rang et âge du lot — éprouvé sur un fichier sain et sur des fichiers abîmés |
| `23_transmission_journal.sql` | Journal des tentatives en append, refus d'enregistrer un envoi accepté sur un fichier non conforme, registre des 28 cas du plan et statut déduit des faits |
| `24_teletransmission_model.sql` | Classement d'un retour et ses limites assumées, rattachement au lot et à la facture, vue `teletransmissions`, brut conservé même quand l'analyse échoue |
| `25_repackage_and_parsing.sql` | Reprise d'un lot rejeté dans un lot au rang neuf, refus de reprendre un lot en attente ou accepté, cohérence du résultat d'analyse |
| `26_cnda_case_library.sql` | Les 24 cas passants préremplis produisent les mêmes montants qu'une saisie manuelle, le mode examen refuse le préremplissage sans rien changer au moteur |
| `27_mock_transport_cycle.sql` | Le cycle complet sur transport simulé : envoi, erreur, reprise, message de service, 531, 900, retour inconnu, illisible, doublon, idempotence, anti-doublon |
| `28_noemie_and_tod.sql` | Familles de retours et parseurs déclarés mais non écrits, motif nommant ETS-DT-003, invariant du centre informatique à 000 en test, TOD faisant autorité en production |

Conserver la base après une exécution, pour l'inspecter :

```bash
TSF_KEEP_TEST_DB=1 ./supabase/scripts/run_tests.sh
```

## Facture B2 — formulaire 606b-09/2025

Les migrations du 2026-08-29 ajoutent ce qu'exige le formulaire officiel. Elles
sont **additives** : elles n'effacent ni ne renomment rien, et leurs rollbacks
restituent exactement le schéma du 2026-08-28 — c'est vérifié en appliquant les
cinq rollbacks puis en rejouant les tests d'origine.

### Tables ajoutées

| Table | Rôle |
|---|---|
| `insureds` | Assuré, quand il n'est pas le bénéficiaire du transport |
| `prescribers` | Prescripteur, son n° AM, son RPPS et sa structure |
| `drivers` | Conducteurs de la société |
| `vehicles` | Véhicules, immatriculation et n° ADS |
| `company_tariffs` | Barème conventionnel versionné par date d'effet |
| `invoice_transports` | Trajets agrégés par une facture, dans l'ordre des feuillets |
| `invoice_lines` | Grille de tarification : FX, KXN, SX1, PEA, TMR |
| `b2_invoice_snapshots` | Instantané figé à la validation, immuable |
| `invoice_documents` | PDF produit, son empreinte SHA-256 et ses feuillets |

### RPC

| Fonction | Ce qu'elle fait |
|---|---|
| `set_invoice_transports(uuid, uuid[])` | Agrège les trajets d'une facture, un seul bénéficiaire, sans double facturation |
| `effective_tariff(code, date)` | Montant conventionnel en vigueur à une date |
| `b2_invoice_readiness(uuid)` | Une ligne par donnée manquante, avec la fiche à ouvrir |
| `b2_invoice_payload(uuid)` | Instantané métier complet, prêt pour le moteur de rendu |
| `validate_invoice(uuid, text, date)` | Contrôle, atteste, fige. Idempotente |
| `register_invoice_document(...)` | Déclare le PDF produit et son empreinte |

### Trois règles qui ne sont pas dans le code applicatif

Elles sont en base, donc valables quelle que soit l'interface qui écrit — iOS,
Studio, `psql` ou un futur connecteur.

1. **Une facture validée est immuable**, statut excepté. Le trigger compare
   l'ancienne et la nouvelle ligne en JSON : toute colonne ajoutée plus tard est
   protégée sans qu'on ait à y penser. Ses lignes et ses trajets le sont aussi,
   sans quoi l'immuabilité serait contournable par la périphérie.
2. **Les totaux se recoupent en centimes entiers.** `base_cents =
   organisme_cents + insured_cents` est une contrainte, pas un calcul. Aucun
   flottant n'intervient nulle part.
3. **Un instantané ne se réécrit pas.** La table n'a aucune policy d'écriture,
   `authenticated` n'a que SELECT, et un trigger refuse UPDATE comme DELETE même
   pour le propriétaire.

### Journalisation et NIR

`MANDATORY_B2_INVOICE.md` interdit de journaliser un NIR. Deux fuites possibles
ont été fermées explicitement :

* le NIR est validé par **trigger**, pas par contrainte `CHECK`. PostgreSQL
  joint à une violation de `CHECK` un `DETAIL: Failing row contains (…)` qui
  recopie la ligne entière dans le journal du serveur ;
* son unicité porte sur `md5(nir)`, si bien qu'une violation d'unicité affiche
  une empreinte et non le numéro. Ce `md5` est une mesure d'hygiène de
  journalisation, **pas** un contrôle de sécurité : le NIR reste en clair dans
  la colonne, protégé par la RLS.

### Privilèges par défaut de Supabase

Supabase pose des `DEFAULT PRIVILEGES` accordant `ALL` à `authenticated` sur
toute table créée dans `public`. Un `revoke … from public, anon` n'enlève donc
rien à ce rôle. Les tables en lecture seule révoquent explicitement
`authenticated` : sans cela, un `UPDATE` sur un instantané serait *accepté* et
réduit à zéro ligne par la RLS, au lieu d'être refusé — la lecture seule ne
serait qu'apparente. C'est la même famille de piège que le `EXECUTE` accordé à
`PUBLIC` sur les fonctions, corrigé en phase 2.

### Jeu de démonstration

Le bloc B2 de `seed.sql` complète la facture `F-…-090` : deux trajets aller et
retour, cinq lignes totalisant exactement son montant d'origine — 7 420
centimes, pour que les agrégats des tests restent vrais — un conducteur, un
véhicule avec n° ADS, un prescripteur et un barème. Elle est laissée **non
validée**, prête à l'être. Les compteurs 8 / 3 / 5 / 1 sont inchangés.

Les NIR du jeu portent un mois de naissance `99`, qui n'existe pas : ils passent
le contrôle de forme tout en étant impossibles à confondre avec le numéro d'une
personne réelle.

## Garde-fou sur les noms de base

La machine héberge `tsf_dev`, `tsf_test` et `transport_sanitaire`, qui
appartiennent à des implémentations antérieures du projet (Vapor/Fluent et
Laravel). Les scripts refusent de détruire toute base dont le nom n'est pas
préfixé par `tsf_supabase_`.
