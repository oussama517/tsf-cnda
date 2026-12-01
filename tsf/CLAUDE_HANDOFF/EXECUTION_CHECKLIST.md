# Checklist d’exécution pour Claude

## Phase 0 — audit obligatoire

- [x] Lire tous les documents de passation.
- [x] Examiner les modèles, repositories, vues et tests existants.
- [x] Compiler les tests avant modification et noter le résultat de référence.
- [x] Présenter les éventuelles divergences entre le modèle iOS et le schéma proposé.
- [x] Ne pas commencer par réécrire les vues.

## Phase 1 — infrastructure Supabase locale

- [x] Initialiser le dossier `supabase/` ~~avec la CLI officielle~~ — arborescence
      écrite à la main au format canonique de la CLI, celle-ci n’étant pas
      installable sans Docker sur cette machine. `supabase init` reconnaîtra la
      structure telle quelle.
- [x] Créer une première migration complète et réversible.
- [x] Ajouter contraintes, index, triggers `updated_at` et enums contrôlés.
- [x] Activer RLS sur chaque table exposée.
- [x] Écrire toutes les policies multi-société.
- [x] Créer le flux d’inscription atomique.
- [x] Créer un seed de développement cohérent.
- [x] Documenter `supabase start`, `db reset`, tests et arrêt.

Arrêt obligatoire après cette phase : fournir le diff, expliquer les choix et exécuter les tests SQL avant l’intégration iOS.

> Phases 0 à 2 réalisées le 2026-08-28. Validation faite sur PostgreSQL 16 local
> avec le shim `supabase/local/00_auth_shim.sql`, Docker et la CLI Supabase
> n’étant pas installés sur la machine. À rejouer via `supabase start` dès que
> Docker sera disponible : GoTrue, PostgREST et le Storage ne sont pas exercés
> par ce mode. Voir `supabase/README.md`.

## Phase 2 — tests backend

- [x] Seed idempotent.
- [x] Doublon d’e-mail refusé.
- [x] Doublon de SIRET refusé.
- [x] Société A invisible et non modifiable par société B.
- [x] Rôle driver incapable de modifier les options administrateur.
- [x] Dashboard égal à `8`, `3`, `5`, `1` pour le seed.
- [x] Transitions de factures invalides refusées.
- [x] Création de lots idempotente.
- [x] Aucun secret dans les migrations ou résultats de test.

## Phase 3 — couche réseau iOS

- [x] Ajouter le SDK Supabase Swift officiel avec une version épinglée.
- [x] Créer un fournisseur de configuration sans secret versionné.
- [x] Créer les DTO distants `Codable`.
- [x] Créer `SupabaseAuthenticationRepository`.
- [x] Créer `SupabaseBusinessRepository`.
- [x] Ajouter un conteneur de dépendances pour choisir local ou distant.
- [x] Conserver `SwiftDataAuthenticationRepository` pour les tests et le mode local.
- [x] Mapper les erreurs réseau/authentification vers les messages existants.
- [x] Restaurer correctement la session Supabase.

> Phase 3 livrée et vérifiée le 2026-08-29, contre la stack Supabase réelle cette
> fois — GoTrue et PostgREST inclus. Les cases étaient en retard sur le code.
> Détail, écarts et faille de privilèges corrigée : `AUDIT_PHASES_0_3.md`.

## Phase 4 — moteurs et synchronisation

- [x] Brancher le tableau de bord distant.
- [~] Brancher les 13 rubriques sans accès direct à Supabase depuis les vues.
      **Patients : fait** — `PatientRepository`, implémentation Supabase avec
      cache SwiftData, la vue ne voit qu'un protocole. Restent 12 rubriques,
      dont 4 vues affichant des lignes écrites en dur. Voir `VIDEO_MATRIX.md`.
- [x] Produire la matrice vidéo -> vue -> moteur -> repository -> table/RPC -> test.
      Livrée dans `VIDEO_MATRIX.md`, avec la liste des champs 606b manquants
      dans `B2_FIELD_GAP.md`.
- [~] Persister le parcours patient, prescription, PEC+, transport et facture.
      Le patient est persisté, y compris ses champs 606b : NIR contrôlé, date de
      naissance, centre de paiement, accident tiers. Prescription, PEC+,
      transport et facture restent en mémoire. Le schéma est prêt de bout en
      bout ; c'est le câblage iOS qui manque.
- [x] Étendre le schéma avec les champs requis par le formulaire B2 606b.
      Migrations `20260829090000` à `20260829090400`, additives, rollbacks
      éprouvés. Détail et écarts : `B2_FIELD_GAP.md`.
- [~] Créer `B2InvoiceSnapshot` et le moteur de génération PDF déterministe.
      L'instantané est fait et immuable (`b2_invoice_snapshots`,
      `public.validate_invoice()`, `public.b2_invoice_payload()`). Le blocage est
      **levé** : un modèle AcroForm canonique de deux pages A4 (page 1 portrait,
      page 2 paysage) et 278 champs a été fourni. Le PDF statique actuellement versionné dans
      `TSF/Resources/Forms/606b-09-2025.pdf` doit être remplacé par cette copie
      après contrôle de l'empreinte. Reste à écrire le remplissage AcroForm, la
      vérification logique/visuelle et l'aplatissement décrits dans
      `ACROFORM_FIELD_MAP.md`.
- [x] Compléter les interfaces SwiftUI nécessaires au 606b.
      Profil Structure, assuré distinct, prescripteur, transport réglementaire,
      tarification, contrôle des sources, signatures séparées et aperçu avec
      zoom sont présents. Ils restent en mémoire et forment le contrat UI à
      brancher, sans devenir la source de vérité.
- [x] Préremplir les données société fixes et les figer à la validation.
      La ville de signature, le n° AM, le cachet et les paramètres B2 viennent
      de `companies` et sont recopiés dans l'instantané. Le contrôle de
      complétude ne les redemande jamais.
- [~] Générer automatiquement l'annexe pour les transports multiples.
      Le nombre de feuillets est dérivé et non saisi (`invoices.has_annex`,
      `annex_sheet_count`, colonnes générées). La génération elle-même dépend du
      moteur de rendu.
- [x] Relier le document validé aux lots de télétransmission et retours NOEMIE.
      `transmission_batch_invoices` et `noemie_returns.invoice_id` existaient
      déjà ; l'immuabilité de la facture validée garantit désormais qu'un lot
      envoyé ne peut plus voir son contenu changer sous lui.
- [ ] Implémenter le cache SwiftData et les upserts.
- [ ] Tester le passage en arrière-plan et le retour en ligne.
- [ ] Définir le comportement hors ligne des mutations avant de l’activer.
- [ ] Ajouter la déconnexion distante sans suppression des données serveur.

> Paquet CNDA « Facturation B2 Nouvelle Convention Taxis » v03.00.00 dépouillé
> le 2026-08-29. Le formulaire visuel statique est versionné, l'immuabilité des barèmes
> historisés est en place (exigence § 2.7), et les règles des cas non passants
> NP 02 et NP 03 sont encodées. Reste à décider : la portée du barème sur trois
> axes — national, caisse, département. Voir `CNDA_CONFORMITY.md`.
>
> Tranche « rubrique Patients » livrée le 2026-08-29 : première des treize à
> passer par un dépôt. 12 tests SQL verts sur les deux environnements, 69 tests
> Swift verts dont 18 d'intégration. Migration SwiftData vérifiée sur une base
> existante du simulateur, sans perte.
>
> Tranche « schéma B2 » livrée le 2026-08-29. 11 tests SQL verts sur le shim
> local **et** sur la stack Supabase, 40 tests Swift verts dont les 11
> d'intégration. Une faille de privilèges a été trouvée et corrigée à cette
> occasion : voir `AUDIT_PHASES_0_3.md`, section « Privilèges par défaut ».
>
> Légende : `[x]` fait, `[~]` partiellement fait avec la limite indiquée.

> Tranche « signatures et attestations » livrée le 2026-08-29, en priorité
> comme demandé. Quatre écarts corrigés par migrations additives : attestation
> de fin de transport absente du schéma, signature du transporteur inexistante
> au niveau facture, deux « Fait à / Le » confondus en un seul, refus du
> transport partagé porté par la facture alors qu'il se déclare par trajet.
> Le contrôle de complétude expose désormais `code`, `source_module`,
> `source_id`, `field_key`, `message` et `severity`, conformément à
> `B2_BACKEND_CONTRACT.md`. 13 tests SQL verts sur les deux environnements,
> 69 tests Swift verts.

> Tranche « chaîne B2 complète » livrée le 2026-08-29. Le parcours que le
> pré-examen CNDA exige tient désormais de bout en bout : facture → tarification
> par le barème → validation et instantané → lot → fichier B2 → envoi → retour
> NOEMIE.
>
> Ajouts : référentiel `tariff_parameters` à trois portées — national, caisse de
> l'ADS, département d'ADS — historisé et non forçable ; moteur tarifaire à cinq
> compartiments avec majorations nuit/férié par règle de majorité de durée,
> abattements de transport partagé et coefficients de retour à vide ; les huit
> actes traceurs ; le plan des enregistrements B2 dans `b2_field_layout` ; le
> sérialiseur et le fichier immuable ; la rubrique Télétransmission branchée sur
> le serveur.
>
> **Seize positions du plan B2 restent déduites** faute de la norme B2 juin 2007
> et de l'annexe « Facturation taxi » 07/2021. `public.b2_layout_gaps()` les
> énumère, et l'écran les affiche. Elles se corrigent par un `UPDATE`, sans
> toucher au générateur.
>
> 14 tests SQL verts sur les deux environnements, 80 tests Swift verts dont 18
> d'intégration, `BUILD SUCCEEDED` sur iPhone 17 Simulator.

## Tranche 2026-08-30 — la facture se remplit

> Le défaut constaté : au bout du parcours, la facture n'était pas remplie.
> Le moteur des 278 champs existait et était testé, mais RIEN ne l'appelait —
> la saisie ne quittait jamais la mémoire de l'appareil, et le moteur ne sait
> lire qu'un instantané serveur.
>
> Livré : `upsert_b2_invoice_draft(jsonb)`, transactionnelle et sous RLS, qui
> COMPOSE les briques existantes (`set_invoice_transports`, `attest_transport`,
> `apply_invoice_pricing`, `next_invoice_number`) sans les dupliquer ; les DTO
> `B2DraftPayload`, le dépôt `B2DraftRepository`, l'adaptateur
> `PrototypeB2DraftAdapter` et le branchement de l'aperçu sur le document rendu.
>
> Deux défauts corrigés au passage :
> `register_invoice_document` recevait `p_kind = "facture"`, valeur absente de
> l'énumération `invoice_document_kind` — tout appel échouait en `22P02`, et
> mon test d'intégration ne l'avait pas montré parce qu'il n'avait jamais été
> exécuté. Et le modèle Swift de l'instantané confondait la signature du
> transporteur avec l'attestation du patient, que le serveur expose bien en
> deux blocs distincts, comme le formulaire.
>
> Le jeu de démonstration a cessé d'être dépendant du calendrier : les deux
> trajets de la facture de référence sont posés sur un jour non majoré, la
> convention taxi majorant les dimanches comme les fériés. Sans cela, le montant
> de 86,68 € cessait d'être vrai un jour sur sept.
>
> 15 suites SQL vertes, 129 tests Swift verts dont un qui part des types du
> parcours et vérifie que le nom du bénéficiaire, le conducteur,
> l'immatriculation, le numéro et le total figurent RÉELLEMENT dans le texte du
> PDF rendu.
>
> Reste avant validation : les deux signatures, et le bucket privé qui doit les
> recevoir.

## Phase 5 — validation finale

- [ ] Tests SQL/RLS réussis.
- [ ] Tests unitaires Swift réussis.
- [ ] Aucun mot de passe dans SwiftData, `UserDefaults`, logs ou DTO persistés.
- [ ] Aucune clé `service_role` dans l’app ou le dépôt.
- [ ] Clean build iPhone 17 Simulator réussi.
- [ ] Icône TSF présente dans la build et visible sur l’écran d’accueil.
- [ ] Parcours complet testé : inscription, connexion, oubli, dashboard, menu et déconnexion.
- [ ] Parcours métier testé : patient -> prescription -> transport -> facture B2 -> télétransmission simulée.
- [ ] PDF 606b et annexes vérifiés visuellement et par contrôle des données.
- [ ] Une facture validée est régénérable à l'identique depuis son instantané.
- [ ] README principal mis à jour avec les commandes reproductibles.

## Format du compte rendu attendu à chaque phase

Claude doit fournir :

1. résultat obtenu ;
2. fichiers ajoutés ou modifiés ;
3. migrations appliquées ;
4. commandes exécutées ;
5. tests et résultats ;
6. limites ou risques restants ;
7. prochaine étape recommandée.
