// =============================================================================
// Jeux d'essai PEC+.
//
// Les valeurs sont fabriquées, pas reprises d'un assuré réel : le NIR employé
// est celui des exemples officiels du GIE, qui est lui-même un jeu de test.
//
// Les MESSAGES officiels, eux, ne sont pas recopiés ici : le corpus PEC+ porte
// la mention « ne peut être diffusé sans l'autorisation d'une personne habilitée
// au GIE SESAM-Vitale ». `officiel.test.ts` les lit sur le disque, à l'endroit
// que TSF_PEC_EXEMPLES désigne, et se déclare ignoré s'ils ne sont pas là.
// =============================================================================

import type { ContextePec } from "../enveloppe.ts";
import type { DemandePec } from "../types.ts";

export const DEMANDE: DemandePec = {
  nirAssure: "1650163220102",
  cleNirAssure: "18",
  dateNaissance: "1998-08-01",
  rangNaissance: 1,
  datePrescription: "2015-05-19",
  dateRealisation: "2015-05-19",
  codePrestation: "TXI",
  soinsAld: true,
  priseEnCharge100: true,
  grandRegime: "01",
};

export const DEMANDE_AT: DemandePec = {
  ...DEMANDE,
  soinsAld: false,
  priseEnCharge100: false,
  soinsAtmp: true,
  dateAtmp: "2015-03-02",
};

export function contexte(): Omit<
  ContextePec,
  "emetteur" | "dateReference" | "nirAssure" | "cleNirAssure" | "dateNaissance" | "rangNaissance" | "logiciel"
> & { readonly logiciel: Omit<ContextePec["logiciel"], "numeroAutorisation"> } {
  return {
    idBam: "fe354739-d735-448e-a905-7b6ec92d19a5",
    idLps: "e02d76da-97e7-4383-b689-115997c1957f",
    temps: "2015-05-19T12:00:00.000Z",
    logiciel: {
      version: "01.00",
      instance: "abcd1234-a001-b005-c001-111111111111",
      nom: "TSF",
    },
  };
}

/** Une réponse nominale, structurée comme le décrit SEL-MP-010 § 3.3.2.2. */
export const REPONSE_SIMPLE = `<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
  <S:Body xmlns:S="http://www.w3.org/2003/05/soap-envelope">
    <ns2:SE_MODALITEPECB2TRANSP xmlns:ns2="urn:ir:se_modalitepecb2transp"
                                xmlns="urn:siram:pn:facturation">
      <FACTURE>
        <BENEFICIAIRE><RangBen>0</RangBen></BENEFICIAIRE>
        <COUVERTURE>
          <GrandRegime>01</GrandRegime>
          <Organisme>261</Organisme>
          <EntiteGestion>988</EntiteGestion>
          <CONTRATS Id="1">
            <NatureAssurance>10</NatureAssurance>
            <CadreReglement>NON</CadreReglement>
          </CONTRATS>
          <CONTEXTE/>
        </COUVERTURE>
        <CADRE><EXECUTION><SERVICE>
          <RMB>
            <Exo>4</Exo>
            <Part><Tux>100</Tux></Part>
            <CONTRAT Id="1"/>
          </RMB>
        </SERVICE></EXECUTION></CADRE>
      </FACTURE>
    </ns2:SE_MODALITEPECB2TRANSP>
  </S:Body>
</soap:Envelope>`;

/** Une réponse à deux couvertures : AMO puis AMC, cas d'une situation CMU-C. */
export const REPONSE_DEUX_COUVERTURES = `<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
  <S:Body xmlns:S="http://www.w3.org/2003/05/soap-envelope">
    <ns2:SE_MODALITEPECB2TRANSP xmlns:ns2="urn:ir:se_modalitepecb2transp"
                                xmlns="urn:siram:pn:facturation">
      <FACTURE>
        <BENEFICIAIRE>
          <RangBen>0</RangBen>
          <SituationParticuliere>CMU-C</SituationParticuliere>
        </BENEFICIAIRE>
        <COUVERTURE>
          <GrandRegime>01</GrandRegime>
          <Organisme>261</Organisme>
          <EntiteGestion>9880</EntiteGestion>
          <CONTRATS Id="1">
            <NatureAssurance>10</NatureAssurance>
            <CadreReglement>OUI</CadreReglement>
          </CONTRATS>
          <CONTEXTE/>
        </COUVERTURE>
        <COUVERTURE>
          <IdOrg>M</IdOrg>
          <CONTRATS Id="2">
            <Contrat>89</Contrat>
            <CadreReglement>OUI</CadreReglement>
          </CONTRATS>
          <CONTEXTE><CadreReglement>15</CadreReglement></CONTEXTE>
        </COUVERTURE>
        <CADRE><EXECUTION><SERVICE>
          <RMB>
            <Exo>0</Exo>
            <Part><Tux>65</Tux></Part>
            <CONTRAT Id="1"/>
          </RMB>
        </SERVICE></EXECUTION></CADRE>
      </FACTURE>
    </ns2:SE_MODALITEPECB2TRANSP>
  </S:Body>
</soap:Envelope>`;

/** Un Fault métier, de code Sender. */
export const FAUT_METIER = `<?xml version="1.0" encoding="UTF-8"?>
<soapenv:Envelope xmlns:soapenv="http://www.w3.org/2003/05/soap-envelope">
  <soapenv:Body>
    <soapenv:Fault>
      <soapenv:Code>
        <soapenv:Value>soapenv:Sender</soapenv:Value>
        <soapenv:Subcode><soapenv:Value>soapenv:pec_ps_15</soapenv:Value></soapenv:Subcode>
      </soapenv:Code>
      <soapenv:Reason>
        <soapenv:Text xml:lang="fr">Le NIR renseigné est inconnu. Veuillez demander l'attestation de l'assuré afin de connaître sa caisse d'affiliation et vérifier son numéro d'immatriculation.</soapenv:Text>
      </soapenv:Reason>
    </soapenv:Fault>
  </soapenv:Body>
</soapenv:Envelope>`;

/** Un Fault technique, de code Receiver, avec son détail. */
export const FAUT_TECHNIQUE = `<?xml version="1.0" encoding="UTF-8"?>
<env:Envelope xmlns:env="http://www.w3.org/2003/05/soap-envelope">
  <env:Body>
    <env:Fault>
      <env:Code>
        <env:Value>env:Receiver</env:Value>
        <env:Subcode><env:Value>env:siram_40</env:Value></env:Subcode>
      </env:Code>
      <env:Reason>
        <env:Text>Le service est temporairement inaccessible. Veuillez renouveler votre demande ultérieurement.</env:Text>
      </env:Reason>
      <env:Detail>
        <Erreur xmlns="urn:siram" severite="fatale" code="pec_err_technique_900">Service indisponible ou en maintenance</Erreur>
      </env:Detail>
    </env:Fault>
  </env:Body>
</env:Envelope>`;

/** Un refus de droits — le seul cas qui compte dans les trois essais. */
export const FAUT_DROITS = `<?xml version="1.0" encoding="UTF-8"?>
<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope">
  <s:Body>
    <s:Fault>
      <s:Code>
        <s:Value>s:Sender</s:Value>
        <s:Subcode><s:Value>s:siram_20</s:Value></s:Subcode>
      </s:Code>
      <s:Reason><s:Text>Vous ne disposez pas des droits suffisants pour accéder à ce service.</s:Text></s:Reason>
      <s:Detail>
        <Erreur xmlns="urn:siram" severite="fatale" code="pec_err_msa_100">Ce service n'est pas autorisé pour le partenaire MSA</Erreur>
      </s:Detail>
    </s:Fault>
  </s:Body>
</s:Envelope>`;
