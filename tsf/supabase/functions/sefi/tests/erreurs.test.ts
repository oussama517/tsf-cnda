// =============================================================================
// Erreurs techniques, erreurs fonctionnelles, et les trois règles de reprise.
//
// La règle du double appel est la plus délicate du corpus : la MÊME erreur
// (`ERR_FT_015`) vaut échec au premier appel et validation au second. Un test
// qui ne distinguerait pas les deux rangs ne prouverait rien.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import {
  DOUBLE_APPEL,
  ERR_FACTURE_DEJA_UTILISEE,
  ERR_LOT_EN_TRAITEMENT,
  exigeSecondAppel,
  lireFault,
  suiteApresValidation,
} from "../erreurs.ts";
import { AVAL, FAULT_SIRAM_40 } from "./fixtures.ts";

describe("Lecture d'un Fault", () => {
  it("lit les trois attributs de siram:Erreur", () => {
    const e = lireFault(FAULT_SIRAM_40);
    assert.ok(e);
    assert.equal(e.code, "siram_40");
    assert.equal(e.messageId, "desir_1020");
    assert.equal(e.severite, "erreur");
    assert.equal(e.message, "Service temporairement indisponible");
  });

  it("rend null quand la réponse ne porte pas de Fault", () => {
    assert.equal(lireFault(AVAL), null);
  });

  it("se rabat sur Code/Value et Reason/Text sans charge siram", () => {
    const xml = `<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
      <soap:Body><soap:Fault>
        <soap:Code><soap:Value>soap:Sender</soap:Value></soap:Code>
        <soap:Reason><soap:Text>Requête malformée</soap:Text></soap:Reason>
      </soap:Fault></soap:Body></soap:Envelope>`;
    const e = lireFault(xml);
    assert.equal(e?.code, "soap:Sender");
    assert.equal(e?.message, "Requête malformée");
    assert.equal(e?.severite, null);
  });

  it("traite une réponse illisible comme une erreur technique, pas une exception", () => {
    // Laisser remonter une erreur d'analyse XML ferait passer un problème de
    // transport pour un défaut du module.
    const e = lireFault("<soap:Envelope><pas");
    assert.equal(e?.code, "reponse_illisible");
    assert.equal(e?.severite, "fatale");
  });

  it("refuse une sévérité hors énumération plutôt que de la relayer", () => {
    const xml = `<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
      <soap:Body><soap:Fault><soap:Detail>
        <Erreur xmlns="urn:siram" severite="catastrophique" code="x">Boum</Erreur>
      </soap:Detail></soap:Fault></soap:Body></soap:Envelope>`;
    assert.equal(lireFault(xml)?.severite, null);
  });

  it("accepte une sévérité préfixée : le XSD la type en QName", () => {
    const xml = `<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
      <soap:Body><soap:Fault><soap:Detail>
        <Erreur xmlns="urn:siram" xmlns:s="urn:siram" severite="s:fatale" code="x">Boum</Erreur>
      </soap:Detail></soap:Fault></soap:Body></soap:Envelope>`;
    assert.equal(lireFault(xml)?.severite, "fatale");
  });
});

describe("La règle du double appel", () => {
  it("reconnaît la paire siram_40 / desir_1020, quel que soit l'attribut qui la porte", () => {
    assert.equal(exigeSecondAppel(lireFault(FAULT_SIRAM_40)), true);
    assert.equal(
      exigeSecondAppel({
        code: `${DOUBLE_APPEL.siram} - ${DOUBLE_APPEL.desir}`,
        message: "",
        severite: "erreur",
        messageId: null,
      }),
      true,
    );
  });

  it("ne se déclenche pas sur une autre erreur technique", () => {
    assert.equal(
      exigeSecondAppel({ code: "siram_99", message: "", severite: "erreur", messageId: null }),
      false,
    );
    assert.equal(exigeSecondAppel(null), false);
  });
});

describe("La suite à donner après une validation", () => {
  const faute = lireFault(FAULT_SIRAM_40);

  it("conclut à la validation dès l'accusé de réception", () => {
    assert.deepEqual(suiteApresValidation(1, null, [], true), { action: "valide" });
  });

  it("rejoue à l'identique au premier siram_40 / desir_1020", () => {
    const suite = suiteApresValidation(1, faute, [], false);
    assert.equal(suite.action, "rejouer_identique");
    assert.match(
      suite.action === "rejouer_identique" ? suite.motif : "",
      /sans changer le numéro de facture ni le numéro de lot/,
    );
  });

  it("ne rejoue jamais deux fois", () => {
    // Le corpus prévoit UN second appel, pas une boucle. Un troisième essai
    // n'est décrit nulle part, donc il n'a pas lieu.
    const suite = suiteApresValidation(2, faute, [], false);
    assert.equal(suite.action, "afficher");
  });

  it("tient ERR_FT_015 au SECOND appel pour une validation", () => {
    assert.deepEqual(
      suiteApresValidation(2, null, [ERR_FACTURE_DEJA_UTILISEE], false),
      { action: "valide" },
    );
  });

  it("tient la MÊME ERR_FT_015 au PREMIER appel pour une erreur à afficher", () => {
    const suite = suiteApresValidation(1, null, [ERR_FACTURE_DEJA_UTILISEE], false);
    assert.equal(suite.action, "afficher");
  });

  it("incrémente le lot sur ERR_FT_007, à n'importe quel rang", () => {
    for (const rang of [1, 2] as const) {
      const suite = suiteApresValidation(rang, null, [ERR_LOT_EN_TRAITEMENT], false);
      assert.equal(suite.action, "incrementer_lot");
    }
  });

  it("affiche quand rien n'est identifiable, sans inventer de reprise", () => {
    const suite = suiteApresValidation(1, null, [], false);
    assert.equal(suite.action, "afficher");
    assert.match(suite.action === "afficher" ? suite.motif : "", /Ni accusé/);
  });
});
