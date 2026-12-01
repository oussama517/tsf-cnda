# TSF — prototype iOS

Prototype SwiftUI iOS 17+ du parcours TSF. L'authentification et les données de démonstration sont locales et persistantes.

## Ouvrir et lancer

1. Ouvrir `TSF.xcodeproj` dans Xcode.
2. Sélectionner le schéma `TSF` et un simulateur iPhone.
3. Lancer avec `⌘R`.

Le fichier `project.yml` permet de régénérer le projet avec `xcodegen generate` si nécessaire.

## Compte de démonstration

- Identifiant : `demo` ou `demo@tsf.fr`
- Mot de passe : `TSFdemo2026!`

Les comptes et données métier utilisent SwiftData. Les mots de passe sont conservés dans le Trousseau iOS et ne sont jamais enregistrés dans SwiftData ou `UserDefaults`. Les inscriptions, changements de mot de passe et données survivent aux relances du simulateur.

Les quatre cartes du tableau de bord du compte démo sont calculées depuis la base locale : 8 transports aujourd'hui, 3 à venir, 5 à facturer et 1 facture rejetée. Les 13 rubriques du menu utilisent le même jeu de données et sont isolées par société.

La rubrique « Administration / Options » permet de réinitialiser la base locale et de recréer le compte démo.

## Tests

```sh
xcodebuild -project TSF.xcodeproj \
  -scheme TSF \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/tsf-derived \
  CODE_SIGNING_ALLOWED=NO test
```

## Backend Supabase

Le dossier `supabase/` contient le schéma versionné, les policies RLS,
l'inscription atomique, les moteurs métier et les tests backend. L'application
iOS n'y est pas encore connectée : les repositories SwiftData restent la seule
implémentation active.

Sur un PostgreSQL local, sans Docker :

```sh
TSF_DEMO_PASSWORD='...' ./supabase/scripts/db_reset.sh
```

```sh
./supabase/scripts/run_tests.sh
```

Avec la CLI Supabase et Docker, `supabase start` puis `supabase db reset`
produisent le même schéma. Les deux modes, leurs limites respectives et les
décisions d'architecture sont détaillés dans [supabase/README.md](supabase/README.md).
