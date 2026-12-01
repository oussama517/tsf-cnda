# Question à adresser au Centre de Service du GIE SESAM-Vitale

**Objet du dossier :** valeur de la zone « Norme » du Type 000 pour un flux
IRIS/B2 émis par un « autres PS ».

Cette question est la dernière zone obligatoire du fichier dont la valeur ne soit
pas établie par un document. Elle tient en une ligne de réponse et peut être
posée en même temps que la demande de tests (ETS-FDC-002), sans attendre.

**Contact :** Centre de Service du GIE SESAM-Vitale —
`centre-de-service@sesam-vitale.fr`, 02 43 57 42 88, du lundi au vendredi
(ETS-DT-001 v01.52.00 § 6.3.1.1).

---

## Texte à envoyer

> Bonjour,
>
> Nous sommes éditeur d'un logiciel de facturation pour sociétés de taxis
> conventionnés, catégorie « Autres PS », et préparons notre campagne de tests
> de chiffrement de transport.
>
> Nous souhaitons confirmer la valeur à porter dans la zone **« Norme »** de
> l'enregistrement **Type 000**, **position 62, longueur 4, format
> alphanumérique**, référencée **[00062]** au § 3.2 d'ETS-DT-003 v02.20.
>
> Le document précise, pour cette zone, que « l'alimentation suit les règles de
> la norme B2 » et donne une valeur explicite — « CP » — pour les seuls flux
> FIDES ACE, FIDES Séjours et MCO CP. Aucune valeur n'est indiquée pour la
> catégorie « Autres PS ».
>
> Notre lecture actuelle est de valoriser cette zone avec « B2 », cadré à gauche
> et complété par des espaces. Nous préférons la faire confirmer plutôt que de
> la déduire : la zone est de présence obligatoire, et une valeur erronée
> exposerait nos flux à un rejet de structure dont le message de service ne
> désignerait pas la cause.
>
> **Notre question est donc :** quelle valeur la zone « Norme » [00062] du
> Type 000 doit-elle porter pour un flux IRIS/B2 émis par un « Autres PS » ?
>
> Pour lever toute ambiguïté, nous ne parlons pas de la zone voisine « Version
> de norme utilisée » [00066], position 66 longueur 2, dont ETS-DT-003 donne la
> valeur littérale « B2 » et que nous valorisons ainsi.
>
> Nous vous remercions par avance.

---

## Pourquoi cette question, et pas une autre

Toutes les autres zones obligatoires du fichier ont leur valeur établie par
ETS-DT-001 v01.52.00, ETS-DT-003 v02.20 ou VALID-PTV-001 v1.05, et sont
couvertes par un test qui les asserte à leur position absolue.

Celle-ci ne l'est pas. Conformément à la règle que nous appliquons partout dans
ce projet, la valeur reste marquée **non confirmée** dans
`public.b2_field_constants` — `('000', 'norme', 'B2', confirmed = false)` — et
la suite de tests 29 vérifie qu'elle le demeure. Elle ne sera passée à
`confirmed` que sur réponse écrite du GIE.

Nous ne la modifions pas dans l'intervalle : la changer sans confirmation
remplacerait une lecture assumée par une autre, sans rien gagner.
