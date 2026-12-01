// =============================================================================
// La requête SE_ACQMODALITEPECB2TRANSP et la lecture de la réponse.
//
// L'ordre des balises suit les `xsd:sequence` du package : un ordre faux passe
// notre relecture et échoue au serveur, sans que le message d'erreur dise
// laquelle des balises est en cause.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { aplatir, centreGestionnairePourB2, construireRequete, lireReponse } from "../message.ts";
import { PecRefus } from "../types.ts";
import { lireDocument, trouver, valeur } from "../xml.ts";
import { DEMANDE, DEMANDE_AT, REPONSE_DEUX_COUVERTURES, REPONSE_SIMPLE } from "./fixtures.ts";

function ordre(xml: string, chemin: string): string[] {
  const n = trouver(lireDocument(xml), chemin);
  assert.ok(n, `${chemin} introuvable`);
  return n.enfants.map((e) => e.local);
}

describe("SE_ACQMODALITEPECB2TRANSP", () => {
  const xml = construireRequete(DEMANDE);

  it("respecte l'ordre du complexType Prescription", () => {
    assert.deepEqual(ordre(xml, "PRESCRIPTION"), ["DatePrescription", "PATIENT", "EltTransport"]);
  });

  it("respecte l'ordre du complexType Patient", () => {
    assert.deepEqual(ordre(xml, "PATIENT"), ["DateNai", "RangNai", "COUVERTURE"]);
  });

  it("imbrique COUVERTURE dans PATIENT, comme le XSD l'impose", () => {
    // Le tableau de SEL-MP-010 § 3.3.1, présenté à plat, ne le montre pas ;
    // AUX_prescription_SE_ACQMODALITEPECB2TRANSP_V00_02.xsd, si.
    const patient = trouver(lireDocument(xml), "PATIENT");
    assert.ok(patient!.enfants.some((e) => e.local === "COUVERTURE"));
    assert.equal(valeur(patient!, "COUVERTURE/ASSURE/Id/Num"), DEMANDE.nirAssure);
    assert.equal(valeur(patient!, "COUVERTURE/ASSURE/Id/Cle"), DEMANDE.cleNirAssure);
  });

  it("respecte l'ordre du complexType ContexteTransport", () => {
    // Motif*, IdentifiantAT?, DateATMP?, DateRealisation?
    assert.deepEqual(ordre(xml, "CONTEXTETRANSPORT"), ["Motif", "Motif", "DateRealisation"]);
  });

  it("écrit les motifs sous leurs valeurs littérales", () => {
    // « valeur "AT" = DE_PEC_010, "ALD" = DE_PEC_011, "CDP100" = DE_PEC_012,
    // "L115" = DE_PEC_013 ».
    const ctx = trouver(lireDocument(xml), "CONTEXTETRANSPORT");
    const motifs = ctx!.enfants.filter((e) => e.local === "Motif").map((e) => e.texte);
    assert.deepEqual(motifs, ["ALD", "CDP100"]);
  });

  it("porte le code prestation dans ModeTransport", () => {
    assert.equal(valeur(lireDocument(xml), "PRESCRIPTION/EltTransport/ModeTransport"), "TXI");
  });

  it("place la date de l'AT/MP avant la date de réalisation", () => {
    const avecAt = construireRequete(DEMANDE_AT);
    assert.deepEqual(ordre(avecAt, "CONTEXTETRANSPORT"), ["Motif", "DateATMP", "DateRealisation"]);
  });

  it("refuse un NIR nul", () => {
    assert.throws(() => construireRequete({ ...DEMANDE, nirAssure: "0" }), (e: unknown) => {
      assert.equal((e as PecRefus).code, "DE_PEC_001");
      return true;
    });
  });

  it("refuse un rang de naissance nul", () => {
    assert.throws(() => construireRequete({ ...DEMANDE, rangNaissance: 0 }), (e: unknown) => {
      assert.equal((e as PecRefus).code, "DE_PEC_004");
      return true;
    });
  });

  it("refuse une date d'AT/MP sans indicateur AT/MP", () => {
    assert.throws(
      () => construireRequete({ ...DEMANDE, dateAtmp: "2015-03-02" }),
      (e: unknown) => (e as PecRefus).code === "DE_PEC_008",
    );
  });

  it("refuse un indicateur AT/MP sans date ni identifiant", () => {
    assert.throws(
      () => construireRequete({ ...DEMANDE, soinsAtmp: true }),
      (e: unknown) => (e as PecRefus).code === "DE_PEC_009",
    );
  });

  it("produit deux fois le même message pour la même demande", () => {
    // Sans cela, comparer une requête à un exemple de référence ne voudrait
    // rien dire : l'ordre des motifs doit être déterministe.
    assert.equal(construireRequete(DEMANDE), construireRequete(DEMANDE));
  });
});

describe("SE_MODALITEPECB2TRANSP — une seule couverture", () => {
  const r = lireReponse(REPONSE_SIMPLE);

  it("lit l'occurrence AMO", () => {
    assert.equal(r.couvertures.length, 1);
    assert.equal(r.couvertures[0].estAmc, false);
    assert.equal(r.couvertures[0].grandRegime, "01");
    assert.equal(r.couvertures[0].organisme, "261");
    assert.equal(r.couvertures[0].entiteGestion, "988");
  });

  it("lit l'exonération et le taux", () => {
    assert.equal(r.justificatifExoneration, "4");
    assert.equal(r.taux, 100);
  });

  it("met à plat dans les termes du dictionnaire", () => {
    const d = aplatir(r);
    assert.equal(d.grandRegime, "01");
    assert.equal(d.caisse, "261");
    assert.equal(d.centre, "988");
    assert.equal(d.natureAssurance, "10");
    assert.equal(d.tiersPayantAmo, false);
    assert.equal(d.tiersPayantAmc, null);
    assert.equal(d.situation, "");
  });
});

describe("SE_MODALITEPECB2TRANSP — deux couvertures", () => {
  const r = lireReponse(REPONSE_DEUX_COUVERTURES);

  it("distingue l'AMC par la seule présence d'IdOrg", () => {
    // « Si l'IdOrg est renseigné, les 3 champs suivants ne le sont pas : il
    // s'agit d'une couverture AMC. »
    const amc = r.couvertures.filter((c) => c.estAmc);
    const amo = r.couvertures.filter((c) => !c.estAmc);
    assert.equal(amc.length, 1);
    assert.equal(amo.length, 1);
    assert.equal(amc[0].idOrg, "M");
    assert.equal(amc[0].grandRegime, null);
  });

  it("rattache le contrat, le type et le destinataire de règlement", () => {
    const d = aplatir(r);
    assert.equal(d.situation, "CMU-C");
    assert.equal(d.typeContrat, "89");
    assert.equal(d.organismeComplementaire, "M");
    assert.equal(d.destinataireReglement, "15");
    assert.equal(d.tiersPayantAmo, true);
    assert.equal(d.tiersPayantAmc, true);
  });

  it("ne prend la nature d'assurance que dans l'occurrence AMO", () => {
    // « Les champs NatureAssurance et DateMaternité sont renseignés uniquement
    // dans l'occurrence de COUVERTURE AMO. »
    assert.equal(aplatir(r).natureAssurance, "10");
  });

  it("garde l'identifiant qui lie RMB au bloc CONTRATS", () => {
    assert.deepEqual(r.couvertures.map((c) => c.id), ["1", "2"]);
  });
});

describe("Cadrage du centre gestionnaire", () => {
  it("complète à quatre caractères par des zéros à gauche", () => {
    // RG_LPS_343, précision (1).
    assert.equal(centreGestionnairePourB2("988"), "0988");
    assert.equal(centreGestionnairePourB2("9880"), "9880");
    assert.equal(centreGestionnairePourB2("88"), "0088");
  });

  it("laisse une valeur absente absente", () => {
    assert.equal(centreGestionnairePourB2(""), "");
  });
});

describe("Réponses illisibles", () => {
  it("refuse une réponse sans SE_MODALITEPECB2TRANSP", () => {
    assert.throws(
      () => lireReponse("<soap:Envelope xmlns:soap='x'><soap:Body/></soap:Envelope>"),
      (e: unknown) => (e as PecRefus).code === "reponse_illisible",
    );
  });
});
