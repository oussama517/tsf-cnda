# Audit des phases 0 à 3 — état réel au 2026-08-29

Cet audit répond à la demande de `START_PROMPT.md` : établir ce qui est
réellement fait, la documentation historique pouvant être en retard sur le code.
Il constate aussi l'inverse — du code livré que la checklist ne cochait pas.

## Verdict

| Phase | Checklist | État réel |
|---|---|---|
| 0 — audit | cochée | conforme |
| 1 — infrastructure Supabase | cochée | conforme, et **dépassée** : validée sur la vraie stack, pas seulement sur le shim |
| 2 — tests backend | cochée | conforme, et renforcée après découverte d'une faille |
| 3 — couche réseau iOS | **non cochée** | **livrée et testée** — la checklist était en retard |
| 4 — moteurs et synchronisation | non cochée | à peine entamée, et le périmètre a changé |

## Ce que la checklist ne disait pas

### La validation backend est allée plus loin qu'annoncé

La note de la phase 1 indique une validation sur PostgreSQL 16 avec le shim
`auth`, Docker n'étant pas installé. Ce n'est plus le cas : `colima` et la CLI
Supabase ont été installés, la stack complète tourne, et les 8 tests SQL passent
désormais **dans les deux environnements**. GoTrue et PostgREST sont donc
réellement exercés.

Deux écarts entre le shim et le vrai `auth.users` ne sont apparus qu'à ce
moment-là, et sont corrigés :

- le shim donnait un défaut à `created_at` et `updated_at`, pas Supabase. GoTrue
  les lit dans un `time.Time` non optionnel : toute connexion échouait sur un
  `500` opaque ;
- la CLI 2.116 refuse `db.major_version = 16` et a renommé `[inbucket]` en
  `[local_smtp]`.

### Une faille de privilèges a été trouvée et corrigée

PostgreSQL accorde `EXECUTE` à `PUBLIC` par défaut sur toute fonction, et
Supabase place `anon` dans `PUBLIC`. Les `GRANT` explicites de la phase 1
n'enlevaient donc rien : **toutes les RPC métier étaient appelables sans
session**. Elles échouaient plus loin, sur le schéma `app`, si bien qu'aucune
donnée n'a fuité — mais la porte était ouverte.

Le test 08 ne l'avait pas vu parce qu'il se contentait de constater qu'un appel
levait une erreur. Il vérifie désormais le privilège lui-même
(`has_function_privilege`), ce qui est la seule formulation qui échoue quand la
porte est ouverte mais que la fonction plante à l'intérieur.

Un `REVOKE` précède maintenant chaque `GRANT`. Seule `email_for_username()`
reste ouverte à `anon`, délibérément : elle doit fonctionner avant toute session
pour le login court.

### Le jeu de démonstration se périmait

`seed.sql` calcule ses dates à l'application. Sur une base persistante, le
tableau de bord tombait à `1/2/5/1` dès le lendemain. Corrigé par
`supabase/local/20_reanchor_demo_dates.sql`, un contrôle de fraîcheur dans
`run_tests.sh` et un réancrage des fixtures. Voir le commit correspondant.

## Phase 3 : livrée, à cocher

Les neuf points sont faits :

| Point | Où |
|---|---|
| SDK Supabase épinglé | `project.yml`, version exacte `2.55.1` |
| Configuration sans secret versionné | `SupabaseConfiguration.swift`, `TSF/Config/*.xcconfig` ignorés par git |
| DTO distants `Codable` | `RemoteModels.swift` |
| `SupabaseAuthenticationRepository` | fichier éponyme |
| `SupabaseBusinessRepository` | fichier éponyme, tableau de bord par RPC |
| Conteneur de dépendances | `AppDependencies.swift`, fabriques `.local` et `.supabase` |
| Mode local conservé | `SwiftDataAuthenticationRepository` inchangé, injectable |
| Erreurs réseau/auth mappées | `RemoteErrorMapping.swift`, `hint` PostgREST → `FieldKey` |
| Session restaurée | `restoreSession()` + `AppStore.start()` |

Un point d'architecture mérite d'être connu de la suite : **Swift autorise une
méthode synchrone à satisfaire une exigence de protocole `async throws`**. Les
implémentations SwiftData se conforment donc sans changer de signature, ce qui a
permis de passer toute la couche en asynchrone sans toucher une ligne des
14 tests d'origine.

## Ce qui reste ouvert en phase 4

Le périmètre a changé : la facture `606b-09/2025` est devenue obligatoire et un
prototype frontend d'environ 4 000 lignes a été ajouté. Trois constats précis :

**Les rubriques ne lisent pas les repositories.** `AuthenticatedViews` route
`patients`, `transports`, `agenda`, `prescriptions` et `invoices` vers les vues
`Prototype*ModuleView`, qui lisent `PrototypeWorkflowStore` — des données **en
mémoire**, perdues à chaque relance.

**Un test ne prouve plus ce que l'utilisateur voit.**
`testDemoDashboardAndAllSectionsComeFromSwiftData` interroge le repository
directement ; il reste vert alors que cinq rubriques sur treize ne l'utilisent
plus. Ce n'est pas un faux test, mais sa portée s'est réduite sans que personne
le remarque.

**Certaines rubriques affichent des données écrites en dur.** Dans
`SupportingModuleViews.swift`, les vues conducteurs, véhicules, utilisateurs et
structure construisent des `SectionRow` littéraux au lieu de lire quoi que ce
soit.

Le détail fonction par fonction est dans `VIDEO_MATRIX.md` ; les champs
manquants pour le 606b sont dans `B2_FIELD_GAP.md`.

## Privilèges par défaut de Supabase — trouvé le 2026-08-29

Une seconde faille de la même famille que celle du `EXECUTE` accordé à `PUBLIC`
est apparue en validant la tranche B2 sur la vraie stack, et **seulement** là :
le shim local ne la reproduisait pas.

Supabase pose des `DEFAULT PRIVILEGES` sur le schéma `public` qui accordent
`ALL` à `authenticated` sur toute table nouvellement créée. Un
`revoke all … from public, anon` n'enlève donc rien à ce rôle, et un `grant
select` ne restreint pas ce qui a déjà été accordé.

Conséquence sur les deux tables voulues en lecture seule — les instantanés de
facture et les documents produits : un `UPDATE` envoyé depuis l'application
était **accepté**, puis réduit à zéro ligne par la RLS. Aucune donnée n'était
modifiée, mais la table n'était pas en lecture seule ; elle en avait seulement
l'apparence, et le trigger d'immuabilité restait l'unique barrière réelle.

Le `REVOKE` vise désormais explicitement `authenticated`. Les tables métier
d'origine ne sont pas concernées : elles reçoivent de toute façon les quatre
privilèges.

La leçon vaut d'être retenue pour la suite : **un test qui vérifie qu'une
écriture ne change rien ne prouve pas qu'elle est refusée.** Le test 10
distingue maintenant les deux, et éprouve l'immuabilité une seconde fois sous un
rôle privilégié, sans le filet des privilèges.

## Vérifié le 2026-08-29

- `BUILD SUCCEEDED` sur iPhone 17 Simulator **et** sur appareil signé.
- 40 tests Swift verts : 14 d'origine, 15 hors ligne, 11 d'intégration.
- 8 tests SQL verts sur le shim local **et** sur la stack Supabase.
- L'erreur de compilation du journal Xcode de la veille n'existe plus dans le
  code actuel.
