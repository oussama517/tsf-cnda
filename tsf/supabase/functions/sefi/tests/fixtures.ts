// =============================================================================
// Une FEL de laboratoire.
//
// Les valeurs viennent du mémento de tests CNDA Taxi déjà employé par les
// suites B2 — numéro de facturation 992521013, caisse 348, régime 01 — pour que
// les deux voies parlent du même transport quand on les compare. Aucune n'est
// une donnée réelle de production, et aucune ne vient du GIE.
// =============================================================================

import type { Fel } from "../types.ts";

export const FEL: Fel = {
  identifiant: "000000123",
  dateFacture: "2026-09-03",
  numeroLot: "501",

  emetteur: { numero: "992521013", email: "emetteur@exemple.invalid" },

  psFacturant: {
    numero: "992521013",
    raisonSociale: "TAXIS CNDA",
    numeroCarte: "0000000000000000",
  },

  prescripteur: {
    numero: "991005000",
    referentiel: "AM",
    codeSpecialite: "01",
    rpps: "11111119910",
  },

  prescription: {
    numero: "PR-2026-0001",
    typePrescription: "0",
    datePrescription: "2025-07-01",
    justificatifPriseEnCharge: "1",
    pec100Demandee: false,
    articleL115: false,
  },

  beneficiaire: {
    nirAssure: "179026322041",
    cleNirAssure: "703",
    dateNaissance: "1979-02-01",
    rang: 1,
    nomFamille: "CINQUANTB",
    prenom: "HOPITAL CNDA",
  },

  couverture: {
    nature: "01",
    natureJustificatifOuvertureDroits: "01",
    tiersPayant: "1",
    grandRegime: "01",
    organisme: "348",
    entiteGestion: "9881",
    contrat: "AMO",
    natureAssurance: "10",
  },

  trajets: [
    {
      identifiant: "TRJ-1",
      naturePrestation: "TAXI",
      distanceParcourue: 24.5,
      distanceFacturee: 20.5,
      dateDepart: "2025-07-01",
      heureDepart: "08:30:00",
      inseeDepart: "38185",
      dateArrivee: "2025-07-01",
      heureArrivee: "09:10:00",
      inseeArrivee: "38053",
      nombreMalades: 1,
      allerRetourAVide: false,
      patientSeul: true,
      vehicule: "AD-001-EF",
      nomConducteur: "MARTIN",
      prenomConducteur: "Jean",
      departementAds: "38",
      numeroAds: "381851",
      codeCaisseAds: "381",
      montantPrestation: 43.01,
    },
  ],

  remboursement: {
    tauxRemboursement: 65,
    baseRemboursement: 43.01,
    montantAmo: 27.96,
    montantAmc: 0,
    resteACharge: 15.05,
  },

  totaux: {
    totalFacture: 43.01,
    totalAmo: 27.96,
    totalAmc: 0,
    resteACharge: 15.05,
  },

  clause: "Je certifie sur l'honneur l'exactitude des informations portées.",
  certificat: "Q0VSVElGSUNBVC1ERS1MQUJPUkFUT0lSRQ==",
};

/** La même FEL avant la réponse de recevabilité : ni clause, ni certificat. */
export const FEL_PROPOSEE: Fel = {
  ...FEL,
  clause: undefined,
  certificat: undefined,
  numeroLot: undefined,
};

/** Une réponse SE_ARCV_FACTRANSP recevable, telle que le XSD la décrit. */
export const ARCV_RECEVABLE = `<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
  <soap:Body>
    <ar:SE_ARCV_FACTRANSP xmlns:ar="urn:ir:se_arcvfactransp"
                          xmlns:f="urn:siram:pn:facturation">
      <f:FACTURE>
        <f:CLAUSE><f:Texte>Je certifie sur l'honneur.</f:Texte></f:CLAUSE>
        <ar:CERTIFICAT><ar:Valeur>Q0VSVElGSUNBVA==</ar:Valeur></ar:CERTIFICAT>
      </f:FACTURE>
    </ar:SE_ARCV_FACTRANSP>
  </soap:Body>
</soap:Envelope>`;

/** Une réponse non recevable : deux diagnostics, ni clause ni certificat. */
export const ARCV_NON_RECEVABLE = `<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
  <soap:Body>
    <SE_ARCV_FACTRANSP xmlns="urn:ir:se_arcvfactransp">
      <FACTURE>
        <DIAGNOSTIC><Code>ERR_FT_120</Code><Libelle>Taux incompatible</Libelle></DIAGNOSTIC>
      </FACTURE>
      <TRSP>
        <DIAGNOSTIC><Code>ERR_FT_205</Code><Libelle>Distance incohérente</Libelle></DIAGNOSTIC>
        <TRJ><Identifiant>TRJ-1</Identifiant></TRJ>
      </TRSP>
    </SE_ARCV_FACTRANSP>
  </soap:Body>
</soap:Envelope>`;

/** Un accusé de réception SE_AVAL_FACTRANSP. */
export const AVAL = `<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
  <soap:Body>
    <SE_AVAL_FACTRANSP xmlns="urn:ir:se_avalfactransp">
      <FACTURE>
        <Numero>000000123</Numero>
        <DateFacturation>2026-09-03</DateFacturation>
        <OrgDest>01348</OrgDest>
        <COUVERTURE>
          <GrandRegime>01</GrandRegime>
          <Organisme>348</Organisme>
          <EntiteGestion>9881</EntiteGestion>
        </COUVERTURE>
        <ENVELOPPE><Lot>501</Lot></ENVELOPPE>
        <AdresseOrgDest><Cmn>GRENOBLE</Cmn></AdresseOrgDest>
        <DateTraitement>2026-09-03T14:02:11</DateTraitement>
      </FACTURE>
    </SE_AVAL_FACTRANSP>
  </soap:Body>
</soap:Envelope>`;

/** Le Fault technique qui commande le second appel. */
export const FAULT_SIRAM_40 = `<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
  <soap:Body>
    <soap:Fault>
      <soap:Code><soap:Value>soap:Receiver</soap:Value></soap:Code>
      <soap:Reason><soap:Text>Erreur technique</soap:Text></soap:Reason>
      <soap:Detail>
        <Erreur xmlns="urn:siram" severite="erreur" code="siram_40"
                messageID="desir_1020">Service temporairement indisponible</Erreur>
      </soap:Detail>
    </soap:Fault>
  </soap:Body>
</soap:Envelope>`;
