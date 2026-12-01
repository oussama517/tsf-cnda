# Passation à Claude — backend et moteurs TSF

## Objectif

Faire évoluer le prototype TSF vers une architecture connectée à Supabase tout en préservant le parcours SwiftUI, les validations, SwiftData comme cache local et la possibilité d’exécuter les tests hors ligne.

Le travail doit être progressif et compilable à chaque étape. Ne pas remplacer toute l’application en une seule modification.

## Ordre de lecture

1. `SOURCE_REFERENCES.md` : documentation AkosOne, vidéo et facture B2 fournies par l'utilisateur.
2. `AKOSONE_BACKEND_HANDOFF.md` : nouveaux écrans, matrice repositories/tables et limites à préserver.
3. `VIDEO_FUNCTIONAL_SPEC.md` : parcours métier extrait de la nouvelle vidéo.
4. `MANDATORY_B2_INVOICE.md` : règle obligatoire de remplissage du 606b.
5. `ACROFORM_FIELD_MAP.md` : inventaire des 278 champs et pipeline PDF.
6. `B2_BACKEND_CONTRACT.md` : instantané, validation, rendu et intégration.
7. `FRONTEND_606B_CONTRACT.md` : inventaire final des interfaces et sources à
   persister sans transformer les types SwiftUI en DTO.
8. `MODULE_DATABASE_FLOW.md` : communication écrans, repositories, tables,
   snapshot, PDF et télétransmission.
9. `CURRENT_STATE.md` : ce qui existe et fonctionne déjà.
10. `BACKEND_AND_ENGINES.md` : architecture cible et règles métier.
11. `EXECUTION_CHECKLIST.md` : ordre obligatoire des travaux et critères d'acceptation.
12. `.env.example` : noms des variables autorisées, sans secret.

Analyses produites en cours de route, à lire avant de toucher au schéma :

- `AUDIT_PHASES_0_3.md` : état réel des phases 0 à 3, écarts avec la checklist.
- `VIDEO_MATRIX.md` : matrice fonction -> vue -> moteur -> repository -> table -> test.
- `B2_FIELD_GAP.md` : champs manquants pour la facture 606b, zone par zone.
- `CNDA_CONFORMITY.md` : écarts avec le paquet officiel CNDA « Facturation B2
  Nouvelle Convention Taxis » v03.00.00, dont l'exigence de traçabilité du
  barème et les règles issues des cas non passants.

## Résultat attendu

- Supabase local reproductible avec migrations versionnées.
- Authentification distante réelle.
- Isolation multi-société par Row Level Security.
- Repositories distants injectables à la place des repositories locaux.
- Synchronisation contrôlée avec SwiftData.
- Moteurs métier testés : transports, prescriptions, facturation, tableau de bord, télétransmissions et retours NOEMIE.
- Facture B2 `606b-09/2025` remplie depuis les données patient, prescription,
  transport et société, via le modèle AcroForm canonique, avec annexe
  automatique, document final aplati et instantané immuable.
- Application compilée et tests exécutés sur iPhone 17 Simulator.

## Compte local existant

Le prototype local contient actuellement :

- identifiant : `demo` ou `demo@tsf.fr`
- mot de passe : `TSFdemo2026!`

Ce secret est réservé au simulateur local. Ne pas l’utiliser en production et ne pas l’insérer dans une migration publique Supabase.

## Règles non négociables

- Ne jamais embarquer la clé Supabase `service_role` dans iOS.
- Ne jamais enregistrer de mot de passe dans SwiftData ou `UserDefaults`.
- Ne pas désactiver RLS pour simplifier le développement.
- Ne jamais accepter aveuglément un `company_id` envoyé par le client.
- Ne pas casser l’icône, le splash, l’inscription, la connexion, le menu ou les 13 rubriques.
- Ne pas supprimer les tests locaux existants.
- Documenter chaque migration et toute décision qui change le modèle métier.
