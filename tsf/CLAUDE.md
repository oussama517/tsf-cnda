# Instructions de passation TSF

Avant toute modification, lire intégralement les fichiers suivants dans cet ordre :

1. `CLAUDE_HANDOFF/README.md`
2. `CLAUDE_HANDOFF/SOURCE_REFERENCES.md`
3. `CLAUDE_HANDOFF/VIDEO_FUNCTIONAL_SPEC.md`
4. `CLAUDE_HANDOFF/MANDATORY_B2_INVOICE.md`
5. `CLAUDE_HANDOFF/CURRENT_STATE.md`
6. `CLAUDE_HANDOFF/BACKEND_AND_ENGINES.md`
7. `CLAUDE_HANDOFF/EXECUTION_CHECKLIST.md`

Le prototype iOS fonctionne déjà. Ne pas le réécrire et ne pas supprimer l’implémentation SwiftData : elle doit rester disponible comme cache hors ligne et comme solution locale injectable.

Ne jamais placer de mot de passe de production, de clé `service_role`, de jeton ou de secret réel dans le dépôt, les sources Swift, les migrations, les seeds ou les fichiers de documentation. Le mot de passe du compte local `demo` documenté dans la passation est uniquement une donnée publique de simulateur.

L’icône TSF et sa configuration Xcode sont validées. Ne pas modifier `AppIcon.appiconset`, la phase Resources de `project.yml` ou l’identité visuelle sans demande explicite.
