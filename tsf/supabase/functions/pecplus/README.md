# Module PEC+

Service d'aide à la prise en charge, pour la facturation **B2**.
**Éteint par défaut**, et séparé du moteur B2 comme du module SEFi.

---

## Ce qui le distingue des deux autres modules

**Il est réellement appelable.** PEC+ s'authentifie par **identifiant et mot de
passe Espace pro**, pas par carte CPx : rien n'empêche un serveur de l'appeler.
C'est la différence avec SEFi, dont le premier appel attend encore la réponse du
GIE sur la lecture de la carte.

**Son corpus n'est pas provisoire.** La page de garde de FACT-SFG-037 v03.11
porte l'état **RÉFÉRENCE**. Le message est donc écrit en entier, et confronté
aux exemples officiels du GIE — pas seulement déclaré.

**Ce n'est pas une voie de facturation.** PEC+ précède la facture et l'éclaire ;
il ne la remplace pas. `facturation_engine()` n'a donc pas été modifiée, et
l'activation de PEC+ ne change l'état d'aucune voie.

---

## Le mot de passe ne va nulle part

SEL-MP-010 § 3.1 :

> « Le couple identifiant / mot de passe ne doit pas être conservé sans
> protection sur le disque dur de l'utilisateur, ni sur tout autre système de
> stockage non volatile. »

Une base de données en est un. Conséquences, toutes vérifiées par des tests :

- **aucune colonne** de `pecplus_*` ne peut accueillir un mot de passe — la
  suite SQL 39 refuse toute colonne dont le nom y ressemblerait ;
- **aucune fonction SQL** du module ne le mentionne ;
- **aucune variable d'environnement** ne le porte ;
- il vit dans un champ **privé** de `SessionPec`, sans accesseur ;
- la requête journalisée passe par `sansMotDePasse()`, et c'est le **seul**
  endroit qui fabrique la valeur journalisable.

Deux autres règles du même paragraphe sont implémentées :

- le couple n'est déclaré conservable qu'**après la première réponse positive** ;
- **le troisième appel après deux mots de passe refusés n'est pas émis** : il
  bloquerait le compte du transporteur. Une erreur métier — un NIR inconnu, par
  exemple — ne compte pas dans ces trois essais.

---

## Ce que le module contient

| Fichier | Rôle |
|---|---|
| `xml.ts` | Écrivain et lecteur XML. Copie délibérée de celui de SEFi : importer le sien créerait un couplage entre deux modules qui doivent rester séparés. |
| `types.ts` | Les données DE_PEC_* et DS_PEC_*, telles que SEL-MP-010 § 2.2 les décrit. |
| `identifiants.ts` | La session : trois essais, trente minutes, conservation après première réponse positive. |
| `enveloppe.ts` | SOAP **1.2**, cinq en-têtes dans l'ordre des exemples officiels, `UsernameToken`. |
| `message.ts` | `SE_ACQMODALITEPECB2TRANSP` et la lecture de `SE_MODALITEPECB2TRANSP`. |
| `erreurs.ts` | L'annexe 1 : Sender, Receiver, SSL 990, repli 999, et le préfixe d'espace de noms à retirer. |
| `traces.ts` | Le fichier CSV de § 3.4 : 29 colonnes, ordre et noms normatifs. |
| `client.ts` | L'appel, avec transport injectable. |
| `config.ts` | Environnement et délais. **Aucune adresse, aucun identifiant.** |
| `index.ts` | Entrée Edge. N'expose que `/etat`. |

---

## Un écart entre le guide et l'exemple officiel

**DS_PEC_125, le destinataire de règlement.** SEL-MP-010 § 3.3.2.2 le place dans
l'occurrence COUVERTURE **AMO** ; l'exemple officiel `WS_PEC+_CMU-C_Response.xml`
le place dans l'occurrence **AMC**, l'AMO portant un `<CONTEXTE/>` vide.

Nous lisons la valeur là où elle se trouve, sans présumer de l'occurrence : elle
est unique dans le message, et elle qualifie la facture. Suivre le texte à la
lettre laisserait la donnée vide sur exactement les cas — CMU-C, AME, ACS — où
elle a un sens. L'écart est la question **Q1** de
[`../../QUESTIONS_GIE_PECPLUS.md`](../../QUESTIONS_GIE_PECPLUS.md).

---

## Ce qui n'écrit pas dans le B2

RG_LPS_343 donne la correspondance entre les données PEC+ et onze positions du
flux B2 — type 2A pour le rattachement et la couverture, type 4A pour
l'exonération et le taux. Cette table est chargée en **référence**, et
`pecplus_proposition()` la lit pour montrer, position par position, ce qui serait
renseigné.

**Rien n'est écrit.** Le raccordement effectif toucherait `prescriptions` et le
sérialiseur B2, tous deux gelés : il sera proposé séparément. Un test structurel
vérifie qu'aucune source du module ne nomme une fonction du moteur B2.

Le cadrage du centre gestionnaire — précision (1) de RG_LPS_343, « cadrant cette
donnée à droite et en la complétant par des zéros à gauche » — est **calculé**
par `centreGestionnairePourB2()` et par `pecplus_proposition()`, sans être
appliqué.

---

## Lancer les tests

```bash
./supabase/scripts/run_pecplus_tests.sh
```

Le test qui compte vraiment, `officiel.test.ts`, confronte notre requête aux
exemples publiés par le GIE et fait relire les cinq réponses officielles par nos
analyseurs. Ces fichiers ne sont pas dans le dépôt — le corpus porte la mention
« ne peut être diffusé sans l'autorisation d'une personne habilitée au GIE
SESAM-Vitale ». Désignez-les :

```bash
TSF_PEC_EXEMPLES="/chemin/vers/Exemples_ServicePECB2_EXP_4.0.1_v2" ./supabase/scripts/run_pecplus_tests.sh
```

Sans cette variable, ce test se déclare ignoré et les autres tournent.

---

## Sources

FACT-SFG-037 v03.11 du 19/10/2016 · SEL-MP-010 v03.11 du 19/10/2016 ·
`ServicePECB2_EXP_4.0.1` et `4.0.4` et leurs XSD · PDT-INF-198, corpus
V02.13.00 du 09/12/2016 · PDT-INF-219 v1.1 · les dix exemples officiels ·
kit d'accompagnement : circuit de support PEC+ TIRAT v1.0, guide des procédures
Espace pro du 11/09/2013.
