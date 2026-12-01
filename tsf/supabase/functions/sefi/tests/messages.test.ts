// =============================================================================
// Les messages WS_FT2 et WS_FT3.
//
// Deux choses se vérifient ici, et la seconde est la plus importante :
//   1. les valeurs sont au bon format — heures sans décalage UTC, taux sans
//      décimale non significative ;
//   2. l'ORDRE des balises est celui des `xsd:sequence` du package. Un ordre
//      faux passe la relecture par nos propres yeux et échoue au serveur.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { heure, lireAccuseReception, lireRecevabilite, montant, soumettre, taux, valider } from "../messages.ts";
import { lireDocument, trouver, valeur } from "../xml.ts";
import { ARCV_NON_RECEVABLE, ARCV_RECEVABLE, AVAL, FEL, FEL_PROPOSEE } from "./fixtures.ts";

/** L'ordre des enfants directs d'un élément, par nom local. */
function ordre(xml: string, chemin: string): string[] {
  const noeud = trouver(lireDocument(xml), chemin);
  assert.ok(noeud, `${chemin} introuvable`);
  return noeud.enfants.map((e) => e.local);
}

describe("Formats", () => {
  it("écrit une heure locale sans décalage UTC", () => {
    // PDT-INF-293 : « pour une heure locale de 15h27, indiquer dans le flux
    // "15:27:00" au lieu de "15:27:00+2:00" ».
    assert.equal(heure("15:27:00+02:00"), "15:27:00");
    assert.equal(heure("15:27"), "15:27:00");
    assert.equal(heure("08:30:45"), "08:30:45");
  });

  it("refuse une heure illisible plutôt que d'en fabriquer une", () => {
    assert.throws(() => heure("midi"), /illisible/);
  });

  it("écrit un taux sans décimale non significative", () => {
    // « Le taux de remboursement est valorisé avec 65 et non avec 65.00 ».
    assert.equal(taux(65), "65");
    assert.equal(taux(65.0), "65");
    assert.equal(taux(66.66), "66.66");
  });

  it("écrit un montant au format ND, point décimal", () => {
    assert.equal(montant(43.01), "43.01");
    assert.equal(montant(13), "13.00");
  });
});

describe("SE_SOUMISFACTRANSP — WS_FT2", () => {
  const xml = soumettre(FEL_PROPOSEE);

  it("respecte l'ordre du complexType Facture_SE_SOUMISFACTRANSP", () => {
    assert.deepEqual(ordre(xml, "FACTURE"), [
      "TOTFAC",
      "EMETTEUR",
      "ORIGINE",
      "BENEFICIAIRE",
      "COUVERTURE",
      "CADRE",
    ]);
  });

  it("respecte l'ordre de BENEFICIAIRE", () => {
    assert.deepEqual(ordre(xml, "BENEFICIAIRE"), [
      "NomFamille",
      "Prenom",
      "DateNai",
      "Rang",
    ]);
  });

  it("respecte l'ordre de COUVERTURE", () => {
    assert.deepEqual(ordre(xml, "COUVERTURE"), [
      "GrandRegime",
      "Organisme",
      "EntiteGestion",
      "Nature",
      "ASSURE",
      "CONTRATS",
      "CONTEXTE",
    ]);
  });

  it("respecte l'ordre de TRJ", () => {
    assert.deepEqual(ordre(xml, "TRJ"), [
      "Identifiant",
      "DEPART",
      "ARRIVEE",
      "Vehicule",
      "NomConducteur",
      "PrenomConducteur",
      "DistanceParcourue",
      "NbPersonnesTransportees",
      "NumeroAutorisation",
      "ADS",
      "IndicateurARVide",
      "PatientSeulSurXkms",
    ]);
  });

  it("porte les quatre totaux, et rien d'autre", () => {
    // SEL-MP-015 § 3.4.1 marque SomNR, TotMajTrjCourt et TotSupplement
    // « balise non utilisée » : les émettre serait ajouter du bruit au message.
    assert.deepEqual(ordre(xml, "TOTFAC"), ["TotFac", "TotPECAMO", "TotPECAMC", "TotRAC"]);
  });

  it("n'émet aucune donnée de tarification majorée", () => {
    // DistanceGPS, DistanceReferentiel et NiveauCertification ne valent qu'en
    // tarification majorée, dont les conditions sont dans PDT-INF-818, absent.
    assert.doesNotMatch(xml, /DistanceGPS/);
    assert.doesNotMatch(xml, /DistanceReferentiel/);
    assert.doesNotMatch(xml, /NiveauCertification/);
  });

  it("porte l'heure de départ sans décalage horaire", () => {
    const depart = trouver(lireDocument(xml), "DEPART");
    assert.equal(valeur(depart!, "Heure"), "08:30:00");
  });

  it("référence le prescripteur par son référentiel", () => {
    const p = trouver(lireDocument(xml), "PRESCRIPTEUR");
    assert.equal(p!.enfants[0].attributs.R, "AM");
    assert.equal(p!.enfants[0].texte, "991005000");
  });

  it("ne porte ni clause ni certificat : ils n'existent pas encore", () => {
    assert.doesNotMatch(xml, /CLAUSE/);
    assert.doesNotMatch(xml, /CERTIFICAT/);
  });
});

describe("SE_VALIDEFACTRANSP — WS_FT3", () => {
  const xml = valider(FEL);

  it("respecte l'ordre du complexType Facture_SE_VALIDEFACTRANSP", () => {
    assert.deepEqual(ordre(xml, "FACTURE"), [
      "Numero",
      "DateFacturation",
      "TOTFAC",
      "CLAUSE",
      "EMETTEUR",
      "ORIGINE",
      "BENEFICIAIRE",
      "COUVERTURE",
      "CADRE",
      "ENVELOPPE",
    ]);
  });

  it("porte le certificat en frère de FACTURE, comme le XSD le veut", () => {
    const racine = lireDocument(xml);
    assert.deepEqual(racine.enfants.map((e) => e.local), ["FACTURE", "CERTIFICAT"]);
    assert.equal(valeur(racine, "CERTIFICAT/Valeur"), FEL.certificat);
  });

  it("porte le numéro de lot dans l'enveloppe technique", () => {
    assert.equal(valeur(lireDocument(xml), "FACTURE/ENVELOPPE/Lot"), "501");
  });

  it("refuse de valider une FEL sans clause ni certificat", () => {
    // FACT-SFG-032 § 2.3.3 : « la FEL est recevable si et seulement si les
    // informations clause et certificat sont renseignées ».
    assert.throws(() => valider(FEL_PROPOSEE), /clause et le certificat/);
  });

  it("refuse de valider une FEL sans numéro de lot", () => {
    assert.throws(() => valider({ ...FEL, numeroLot: undefined }), /numéro de lot/);
  });
});

describe("Lecture de SE_ARCV_FACTRANSP", () => {
  it("déclare recevable quand la clause ET le certificat sont là", () => {
    const r = lireRecevabilite(ARCV_RECEVABLE);
    assert.equal(r.recevable, true);
    assert.equal(r.clause, "Je certifie sur l'honneur.");
    assert.equal(r.certificat, "Q0VSVElGSUNBVA==");
    assert.deepEqual(r.diagnostics, []);
  });

  it("déclare non recevable en l'absence des deux, et rend les diagnostics", () => {
    const r = lireRecevabilite(ARCV_NON_RECEVABLE);
    assert.equal(r.recevable, false);
    assert.equal(r.clause, null);
    assert.equal(r.certificat, null);
    assert.deepEqual(
      r.diagnostics.map((d) => [d.code, d.trajet ?? null]),
      [["ERR_FT_120", null], ["ERR_FT_205", "TRJ-1"]],
    );
  });

  it("rattache un diagnostic de trajet à son identifiant", () => {
    const r = lireRecevabilite(ARCV_NON_RECEVABLE);
    const trajet = r.diagnostics.find((d) => d.code === "ERR_FT_205");
    assert.equal(trajet?.trajet, "TRJ-1");
    assert.equal(trajet?.libelle, "Distance incohérente");
  });

  it("refuse une réponse qui n'en est pas une", () => {
    assert.throws(
      () => lireRecevabilite("<soap:Envelope xmlns:soap='x'><soap:Body/></soap:Envelope>"),
      /illisible/,
    );
  });
});

describe("Lecture de SE_AVAL_FACTRANSP", () => {
  it("lit l'accusé de réception", () => {
    const ar = lireAccuseReception(AVAL);
    assert.equal(ar.numeroFacture, "000000123");
    assert.equal(ar.dateFacture, "2026-09-03");
    assert.equal(ar.numeroLot, "501");
    assert.equal(ar.organismeDestinataire, "01348");
    assert.equal(ar.grandRegime, "01");
    assert.equal(ar.organisme, "348");
    assert.equal(ar.entiteGestion, "9881");
    assert.equal(ar.dateTraitement, "2026-09-03T14:02:11");
  });

  it("refuse une réponse sans FACTURE", () => {
    assert.throws(
      () =>
        lireAccuseReception(
          "<SE_AVAL_FACTRANSP xmlns='urn:ir:se_avalfactransp'></SE_AVAL_FACTRANSP>",
        ),
      /aucune FACTURE/,
    );
  });
});
