# Module SEFi

Voie de facturation en ligne (FEL) pour les taxis conventionnés, spécialité 56.
**Éteinte par défaut**, et séparée de bout en bout de la chaîne B2.

---

## En une phrase

Ce module sait **construire** un message SEFi et **refuser** tout ce que le
package DRAFT ne permet pas de faire. Il n'émet rien sur le réseau, parce qu'il
ne le peut pas encore : chaque appel exige une assertion PS produite à partir de
la carte CPx, et aucun fournisseur d'assertion n'existe.

---

## Le drapeau

Une seule porte : `sefi.actif(company_id)`, qui lit `sefi_settings.enabled`.
Faux par défaut, et **l'absence de ligne vaut désactivé**. Aucun chemin ne le
lève tout seul.

Côté TypeScript, `SefiProvider.disponible()` reçoit cet état ; `B2Provider`
`disponible()` ne prend **aucun argument**, ce qui garantit structurellement
qu'il ne peut pas dépendre de SEFi.

---

## Ce que le module contient

| Fichier | Rôle |
|---|---|
| `xml.ts` | Écrivain et lecteur XML minimal, sans dépendance. Cherche par nom **local** : les préfixes d'espace de noms sont au choix de l'émetteur. |
| `types.ts` | Le modèle d'une FEL, d'après SEL-MP-015 § 2.3.1. Chaque champ porte sa référence `EF_…`. |
| `enveloppe.ts` | SOAP **1.2**, quatre en-têtes dans l'ordre du WSDL : `wsse:Security`, `ctxlps:ContexteLPS`, `ctxbam:ContexteBAM`, `wsa:MessageID`. |
| `messages.ts` | `SE_SOUMISFACTRANSP` (WS_FT2) et `SE_VALIDEFACTRANSP` (WS_FT3) ; lecture de `SE_ARCV_FACTRANSP` et `SE_AVAL_FACTRANSP`. |
| `erreurs.ts` | Fault technique contre diagnostic fonctionnel, et les trois règles de reprise du corpus. |
| `assertion.ts` | Le **port** d'authentification. Aucune implémentation : voir plus bas. |
| `scor.ts` | Pièces justificatives — modèle de données seulement. |
| `engine.ts` | `FacturationEngine`, `B2Provider`, `SefiProvider`. |
| `config.ts` | Environnement et délais. **Aucune adresse, aucun identifiant.** |
| `index.ts` | Entrée Edge. N'expose que `/voies` et `/etat`. |

---

## Ce qu'il ne fait pas, et pourquoi

**Il n'authentifie personne.** SEL-MP-015 § 3.1 : « le poste de travail doit
disposer de composants permettant au progiciel d'accéder aux cartes à puces […]
CryptoLib de l'ANS ». TSF est une application iOS adossée à un serveur : ni
lecteur PC/SC, ni CryptoLib, ni GALSS. `AssertionIndisponible` refuse avec le
code `assertion_indisponible`. Question **Q4** au GIE.

**Il ne construit aucun fichier SCOR.** FACT-SFG-033 § 1.4 annonce que les SFG
SCOR sont fournies aux éditeurs ; elles ne sont pas dans le package. Le format
SCANORDO, la structure du lot et le message SEH sont donc inconnus.
`construireScanordo()`, `construireEnteteSeh()` et `construireMessageScor()`
refusent avec `sfg_scor_absentes`. Question **Q1**.

**Il n'appelle ni WS_BS1 ni WS_BS2.** Leur contrat est livré séparément
(« Package TLSi service transverse bénéficiaire »), absent d'ici. Seule la
structure `DonneesBeneficiaire` est posée, d'après les champs que FACT-SFG-032
RG_FTE202 énumère nommément.

**Il n'émet aucune donnée de tarification majorée.** `DistanceGPS`,
`DistanceReferentiel` et `NiveauCertification` existent dans le XSD mais ne
valent qu'en tarification majorée, dont les conditions vivent dans PDT-INF-818,
absent. Le guide interdit par ailleurs toute saisie manuelle de ces champs.

**Il n'appelle pas WS_FT4.** RG_FTE590 impose de le désactiver en tarification
socle, qui est celle que TSF applique.

---

## Les trois règles de reprise

Elles sont dans `erreurs.ts`, et le corpus n'en décrit pas d'autres.

1. **`siram_40` / `desir_1020`** en retour de WS_FT3 → représenter la même FEL,
   automatiquement, **sans changer le numéro de facture ni le numéro de lot**.
2. Si le second appel rend **`ERR_FT_015`** (« le numéro de la facture est déjà
   utilisé »), la FEL est **réputée validée**. La même erreur au *premier* appel
   est une erreur ordinaire à afficher — le rang compte.
3. **`ERR_FT_007`** (« lot déjà en traitement ») → incrémenter le numéro de lot
   et resoumettre.

---

## Isolement

`tests/isolation.test.ts` ne vérifie aucun comportement : il vérifie des
**absences**.

- Aucun fichier du module n'importe quoi que ce soit de `teletransmission/`.
- Aucun fichier de `teletransmission/` n'importe quoi que ce soit d'ici.
- Aucun import ne remonte au-dessus du dossier.
- Aucune adresse de téléservice n'apparaît dans le code (elles vivent dans
  `sefi_endpoints`, avec leur source citée).
- Aucune variable d'environnement de forme certificat, secret, jeton ou carte.
- **Aucun `fetch`** : le module prépare, il n'envoie pas.

Côté SQL, la suite `38_sefi_module.sql` vérifie en plus qu'aucune clé étrangère
de SEFi vers une table du B2 n'est bloquante, qu'aucune colonne `sefi` n'a été
ajoutée à une table du B2, et qu'activer la voie SEFi laisse l'état de la voie
B2 rigoureusement identique.

---

## Lancer les tests

```bash
./supabase/scripts/run_sefi_tests.sh
```

Ils sont aussi enchaînés par `run_tests.sh`, après les suites SQL et les tests
de transport.

---

## Statut du corpus

**Tous** les documents du package portent l'état `PROVISOIRE`, et le package
lui-même est estampillé `DRAFT`. Aucune règle implémentée ici ne doit être tenue
pour définitive avant la version référencée. Les onze questions ouvertes sont
dans [`../../QUESTIONS_GIE_SEFI.md`](../../QUESTIONS_GIE_SEFI.md).
