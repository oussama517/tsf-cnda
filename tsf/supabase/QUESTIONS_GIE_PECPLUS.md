# Questions au Centre de Service GIE SESAM-Vitale — PEC+ (corpus V02.13.00)

**Émetteur** : HK INVEST — logiciel TSF v1.0, taxi conventionné, spécialité 56.
**Objet** : intégration du service d'aide à la prise en charge, PEC+ B2.
**Corpus lu** : PDT-INF-198 (V02.13.00 du 09/12/2016), FACT-SFG-037 v03.11,
SEL-MP-010 v03.11, ServicePECB2_EXP_4.0.1 et 4.0.4, PDT-INF-219 v1.1, les dix
exemples officiels, et le kit d'accompagnement (circuit de support, procédures
Espace pro).
**Voie** : portail IRIS / Centre de Service.

Ces questions ne portent que sur des points que la lecture du corpus ne permet
pas de trancher. Le reste a été implémenté d'après les documents, et confronté
aux exemples officiels.

---

## Q1 — Contradiction entre le guide et l'exemple officiel sur DS_PEC_125

**C'est la question la plus concrète du lot : elle change une valeur du flux B2.**

SEL-MP-010 § 3.3.2.2 écrit :

> « Le champ `cadreReglement` du bloc CONTEXTE est renseigné uniquement dans
> l'occurrence COUVERTURE **AMO**. Il correspond au destinataire de règlement
> (DS_PEC_125) à renseigner dans la facture B2 (T2, pos. 115-116). »

Or l'exemple officiel `WS_PEC+_CMU-C_Response.xml`, livré dans
`Exemples_ServicePECB2_EXP_4.0.1_v2.zip`, fait l'inverse :

```xml
<COUVERTURE>
  <GrandRegime>01</GrandRegime><Organisme>261</Organisme><EntiteGestion>9880</EntiteGestion>
  <CONTRATS Id="1"><NatureAssurance>10</NatureAssurance><CadreReglement>OUI</CadreReglement></CONTRATS>
  <CONTEXTE/>                                   <!-- occurrence AMO : VIDE -->
</COUVERTURE>
<COUVERTURE>
  <IdOrg>M</IdOrg>
  <CONTRATS Id="2"><Contrat>89</Contrat><CadreReglement>OUI</CadreReglement></CONTRATS>
  <CONTEXTE><CadreReglement>15</CadreReglement></CONTEXTE>   <!-- occurrence AMC -->
</COUVERTURE>
```

Le même schéma se retrouve dans l'exemple `TPi ACS`.

**Questions.**
1. Laquelle des deux sources fait foi : le texte du § 3.3.2.2, ou les exemples ?
2. Un LPS qui ne lirait DS_PEC_125 que dans l'occurrence AMO, comme le texte le
   demande, obtiendrait une valeur **vide** dans exactement les cas — CMU-C,
   AME, ACS — où le destinataire de règlement a un sens. Est-ce le comportement
   attendu ?

En attendant votre réponse, nous lisons la valeur là où elle se trouve, sans
présumer de l'occurrence : elle est unique dans le message, et elle qualifie la
facture, pas une couverture.

---

## Q2 — Le cadre d'interopérabilité n'est pas dans la livraison

SEL-MP-010 § 1.2 cite comme document de référence le **cadre d'interopérabilité
des téléservices intégrés, CI-CNAMTS-DC v1.0.2 ou supérieur**, et le § 3
renvoie à ses volets « Web-service », « Liaison sécurisée avec authentification
du téléservice », « Transmission de l'identifiant et du mot de passe » et
« Assertions et contexte ».

PDT-INF-198 le liste bien au corpus V02.13.00, sous `ci-1.0.2_2013-03-22.zip`,
accompagné d'un erratum — mais ni l'un ni l'autre ne figurent dans le package
qui nous a été remis.

**Questions.**
1. Pouvez-vous nous communiquer le cadre d'interopérabilité v1.0.2 et son
   erratum ?
2. Quelle version est aujourd'hui applicable : la 1.0.2 ou une version
   supérieure ?

Sans ce document, l'exigence « liaison sécurisée avec authentification du
téléservice » n'est pas vérifiable : nous ne savons pas si une authentification
mutuelle TLS s'ajoute à l'identifiant et au mot de passe.

---

## Q3 — Espace pro, mot de passe, et architecture serveur

FACT-SFG-037 § 2.1 et SEL-MP-010 § 3.1 décrivent une saisie de l'identifiant et
du mot de passe « au démarrage de sa session dans le LPS », avec conservation en
mémoire du poste et déconnexion automatique après trente minutes d'inactivité.

TSF est une application mobile adossée à un serveur : c'est le serveur qui
émettrait l'appel SOAP.

**Questions.**
1. La saisie peut-elle avoir lieu sur le poste du transporteur, le couple étant
   transmis au serveur pour la durée de la session et jamais persisté ? C'est ce
   que nous avons implémenté — aucune colonne de notre base ne peut accueillir
   un mot de passe, et un test structurel le vérifie à chaque exécution.
2. Le plafond de trente minutes s'apprécie-t-il sur l'inactivité de
   l'utilisateur, ou sur l'intervalle entre deux appels au téléservice ?
3. Un même transporteur peut-il avoir plusieurs sessions simultanées, et cela
   compte-t-il dans les trois saisies erronées ?

---

## Q4 — Les trois saisies erronées

SEL-MP-010 § 3.1 : « 3 saisies erronées consécutives du mot de passe bloquent
l'accès au service. »

**Questions.**
1. Quel code d'erreur le service renvoie-t-il lorsqu'un mot de passe est refusé,
   et lorsqu'un compte est bloqué ? L'annexe A1-2 ne semble décrire que
   `siram_20` — « Vous ne disposez pas des droits suffisants » — dont le détail
   `pec_err_msa_100` évoque un partenaire MSA, ce qui n'est pas la même chose
   qu'un mot de passe refusé.
2. Le compteur est-il tenu par le service ou par le poste ? Autrement dit :
   un LPS qui refuserait d'émettre le troisième appel — ce que nous faisons —
   protège-t-il effectivement le compte ?
3. Le compteur se remet-il à zéro après une authentification réussie, ou
   après un délai ?

---

## Q5 — Le nom du fichier de traces

SEL-MP-010 § 3.4 impose le gabarit :

```
PECTPIACS_traces_<nom du logiciel>_<version du logiciel>_<date>_<incrément>_<UUID>.csv
```

Le préfixe `PECTPIACS` et l'objet du courriel `[PECTPIACS]` évoquent le
dispositif TPi/ACS, alors que PDT-INF-198 indique que la fiche PDT-INF-353
« Prise en compte dispositif TPI ACS AMO AMC » a été **supprimée** du corpus
V02.13.00 et intégrée aux SFG.

**Questions.**
1. Le préfixe `PECTPIACS` reste-t-il celui à employer, ou a-t-il changé avec la
   V02.13.00 ?
2. L'envoi des traces à `Relations-Industriels@sesam-vitale.fr` concerne-t-il
   toujours la seule période de présérie, ou est-il attendu en continu ?
3. Le format CSV attend-il un encodage particulier — UTF-8, ISO-8859-1 — et une
   fin de ligne particulière ? Le guide ne le précise pas.

---

## Q6 — Le cas particulier CP1 et les taxis

FACT-SFG-037 § 2.5.2 [CP1] et RG_LPS_342 [CP1] décrivent trois conditions
(C1 maternité au 01/07/16, C2 maladie avec exonération 4 au 01/07/16, C3 toute
situation au 01/01/17) qui imposent d'ignorer la valeur `DS_PEC_130` rendue par
le service et d'afficher « OUI ». Les deux paragraphes ajoutent : « **à noter
que les Taxis (spécialité 56) ne sont pas concernés par ce cas particulier** ».

**Questions.**
1. Confirmez-vous qu'un LPS exclusivement taxi n'a pas à implémenter CP1 ?
2. La condition C3, datée du 01/01/2017 et portant sur « toute situation », a-t-elle
   depuis été étendue aux taxis par un texte ultérieur au corpus V02.13.00 ?

---

## Q7 — Version du WSDL et action SOAP

Deux contrats sont livrés : `ServicePECB2_EXP_4.0.1` et `ServicePECB2_EXP_4.0.4`,
ce dernier décrit par PDT-INF-198 comme « adapté pour une meilleure intégration
sous java et .net ». Or le `soapAction` du 4.0.4 vaut toujours
`urn:servicepecb2:**4.0.1**:calculer`.

**Questions.**
1. Confirmez-vous que c'est bien cette valeur qu'il faut émettre, y compris avec
   le contrat 4.0.4 ? Nous l'avons reprise telle quelle sans la « corriger ».
2. Quel contrat recommandez-vous pour une implémentation neuve ?
3. Une version postérieure à la 4.0.4 est-elle disponible ?

---

## Q8 — Statut du document

La page de garde de FACT-SFG-037 v03.11 porte l'état **RÉFÉRENCE**, mais son
§ 1.2 « Statut du document » indique **EN COURS**.

**Question.** Lequel des deux fait foi ? Nous avons implémenté en tenant le
corpus pour référencé — c'est ce qu'indiquent la page de garde et le fait que
§ 2.5 annonce une « vérification de conformité du logiciel au CNDA ».

---

## Q9 — Régimes ouverts et procédure d'autorisation

FACT-SFG-037 § 2.1 : « le service est ouvert pour les assurés relevant des
différents régimes obligatoires. Toutefois, cette ouverture est progressive. Les
régimes pour lesquels ce service est disponible sont présentés sur le Portail
Industriels du GIE SESAM-Vitale. »

**Questions.**
1. Où trouve-t-on aujourd'hui la liste à jour des régimes ouverts, et sous
   quelle référence ?
2. Le numéro d'autorisation CNDA de type « 4 » exigé par SEL-MP-010 § 3.2 est-il
   le même que celui exigé pour SEFi, ou faut-il en demander un par téléservice ?
3. La procédure d'autorisation PEC+ est-elle indépendante de l'homologation B2 en
   cours, ou l'une conditionne-t-elle l'autre ?
