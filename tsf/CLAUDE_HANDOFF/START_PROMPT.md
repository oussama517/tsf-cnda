# Message à envoyer à Claude

Copier le message suivant dans Claude Code depuis la racine du projet :

```text
Tu prends en charge la suite backend du projet TSF : Supabase, migrations, repositories, moteurs métier, instantané B2, stockage documentaire, remplissage AcroForm et intégration aux interfaces SwiftUI existantes. Ne redessine pas la navigation et ne remplace pas les écrans déjà réalisés.

Commence par lire intégralement CLAUDE.md, puis tous les fichiers du dossier CLAUDE_HANDOFF dans l'ordre indiqué, notamment AKOSONE_BACKEND_HANDOFF.md. Examine ensuite le code iOS existant et exécute les tests actuels pour établir une référence.

Analyse la nouvelle vidéo référencée dans SOURCE_REFERENCES.md et utilise VIDEO_FUNCTIONAL_SPEC.md comme première extraction à vérifier. Lis ensuite intégralement MANDATORY_B2_INVOICE.md, ACROFORM_FIELD_MAP.md, B2_BACKEND_CONTRACT.md, FRONTEND_606B_CONTRACT.md et MODULE_DATABASE_FLOW.md. Inspecte les deux pages du modèle AcroForm canonique. Le PDF aplati « Facture à remplir logiciel B2.pdf » est uniquement la référence visuelle officielle et ne possède aucun champ interactif. Le second PDF rempli est uniquement un exemple visuel contenant des données personnelles : ne les copie jamais dans le dépôt, les seeds, les tests, les captures ou la documentation.

La facture 606b est obligatoire pour tous les transports taxi conventionnés terminés. Elle doit être alimentée progressivement depuis les informations du patient, de l'assuré, de la prescription, du transport, de la tarification et de la télétransmission. Les informations de l'entreprise proviennent de la société associée au compte, sont préremplies sans ressaisie et sont figées dans l'instantané de la facture validée.

Le nouveau modèle possède 278 champs AcroForm. L'ancienne consigne de placement par coordonnées est obsolète. Le modèle canonique vérifié, le remplissage, le contrôle des apparences, les annexes et l'aplatissement sont désormais implémentés. Audite leur état réel et réutilise cette chaîne sans la réécrire. L'interface conserve le fond plat uniquement comme repli lorsque le document serveur n'est pas disponible. La signature du transporteur est recueillie manuellement pour chaque facture et reste distincte de l'attestation du patient et du cachet permanent.

Respecte strictement l'architecture et les règles de sécurité de la passation. Ne supprime pas SwiftData, ne réécris pas les vues, ne modifie pas l'icône TSF et n'ajoute aucun secret au dépôt.

Commence par auditer ce qui est déjà réalisé dans les phases 0 à 4 de EXECUTION_CHECKLIST.md, car la documentation historique peut être en retard sur le code. Le backend n'est pas vide : migrations, RLS, tables B2, readiness et snapshot JSON existent déjà; le tableau de bord et Patients sont connectés, tandis que les douze autres rubriques utilisent encore un fallback ou PrototypeWorkflowStore. Les interfaces B2 ont été complétées dans PrototypeWorkflowStore mais restent en mémoire : branche-les progressivement aux repositories et à B2InvoiceSnapshot sans en faire une source de vérité. Suis précisément la matrice modules/tables de MODULE_DATABASE_FLOW.md. Présente ton analyse avant toute migration destructive ou intégration réglementaire réelle.

Le contrat frontend final expose désormais le nom de naissance de l'assuré, le cachet fixe, l'identité séparée du prescripteur, les 17 données par trajet, le code de supplément local, les attestations et subrogations, les tracés de signatures conservés en session, les cinq lignes tarifaires en centimes et les erreurs `module/fieldKey`. Branche exactement ce contrat tel que décrit dans FRONTEND_606B_CONTRACT.md, sans importer les types `Prototype*` dans les DTO ou le backend.

La chaîne de signature a depuis été complétée : actif patient par transport, signature transporteur propre à la facture, bucket privé `signature-assets`, dépôt par empreinte et RPC de rattachement. Audite-la et conserve ces invariants ; ne la reconstruis pas. Ajoute seulement des migrations additives après audit.

Travaille ensuite par tranches verticales compilables, sans supprimer de fonctionnalité. Après chaque tranche, fournis les fichiers modifiés, migrations, commandes, tests, résultat du build et écarts restants. Le résultat final doit inclure les tests SQL/RLS, les tests Swift, un BUILD SUCCEEDED sur iPhone 17 Simulator et la validation du parcours patient -> prescription -> transport -> facture B2 -> télétransmission simulée.

Codex vient également d'ajouter, sous le thème TSF inchangé, les sous-modules Structure (Caisses, Mutuelles, Prescripteurs, Véhicules, Chauffeurs, Sites, Articles, Clients divers, Contacts, Codes postaux) et Administration (Tarifs, TVA, Modes de règlement, Options), ainsi que les interfaces mockées Factures libres, Retours NOEMIE, Suivi financier et États. Leurs modèles de présentation sont dans AkosPresentationModels.swift et leur contrat backend complet est dans AKOSONE_BACKEND_HANDOFF.md. Branche-les derrière des protocols sans faire des types Prototype* des DTO. Audite d'abord les services existants : ne recrée jamais le moteur AcroForm, les signatures, la tarification ou la chaîne B2 déjà présents.
```
