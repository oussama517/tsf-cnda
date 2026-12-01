// =============================================================================
// Qui a le droit d'envoyer un flux NON chiffré, et sous quelle forme.
//
// Le volet technique CNDA Taxi rev2 § 1.2.5 dispense les flux taxis en Iris B2
// du chiffrement de transport. VALID-PTV-001 § 6.9.2 prévoit la même chose pour
// deux tests de la campagne GIE. Ce sont deux profils de RECETTE, et
// l'autorisation s'arrête à eux : en production, un flux en clair reste soumis
// à `SMTP_ENCAPSULATION`, donc refusé tant que le CNDA n'a pas communiqué la
// forme attendue.
//
// Ces assertions portent sur la règle elle-même, et sur le message qu'elle fait
// produire — l'entité MIME de l'annexe A3-1 d'ETS-DT-001, dont tout écart vaut
// un message de service 1040.
// =============================================================================

import { strict as assert } from "node:assert";
import { Buffer } from "node:buffer";
import { describe, it } from "node:test";

import { encapsulationEnClairAutorisee, monterMessage } from "../smtp.ts";
import { preparerFluxEnClair } from "../chiffrement.ts";
import type { EnveloppeSmtp, FichierB2 } from "../transport.ts";

/** La norme veut des enregistrements de 128 caractères : le fichier les porte. */
const ligne = (debut: string) => debut.padEnd(128, " ");

const FICHIER: FichierB2 = {
  filename: "992521013_LOT-2026-001.b2",
  content: `${ligne("000TP00000992521013")}\n${ligne("999TP00000992521013")}\n`,
  sha256: "0".repeat(64),
  recordCount: 2,
  totalCents: 1300,
  isTest: true,
};

const ENVELOPPE: EnveloppeSmtp = {
  subject: "IR/00000992521013/2026091722145270779/00001",
  compostage: "2026091722145270779",
  exercice: "00000992521013",
  invoiceCount: 1,
  contentDescription: "IRISTEST/B2",
  recipientAddress: "01348@348.01.rss.fr",
  isTest: true,
  encryptionSoftwareId: "",
};

describe("Flux non chiffré : les profils autorisés", () => {
  it("CNDA_TEST y a droit : c'est la dispense du volet technique § 1.2.5", () => {
    assert.equal(encapsulationEnClairAutorisee("aucun", "CNDA_TEST"), true);
  });

  it("GIE_VALIDATION garde le sien, inchangé", () => {
    assert.equal(encapsulationEnClairAutorisee("aucun", "GIE_VALIDATION"), true);
  });

  it("PRODUCTION ne l'a pas : un flux réel en clair reste refusé par défaut", () => {
    assert.equal(encapsulationEnClairAutorisee("aucun", "PRODUCTION"), false);
  });

  it("un transport qui chiffre ne passe jamais par cette piste", () => {
    for (const profil of ["CNDA_TEST", "GIE_VALIDATION", "PRODUCTION"] as const) {
      assert.equal(encapsulationEnClairAutorisee("cms", profil), false, profil);
    }
  });
});

describe("Flux non chiffré sous CNDA_TEST : la forme reste celle de l'annexe A3-1", () => {
  const octets = new TextEncoder().encode(FICHIER.content.replace(/\n/g, ""));

  it("single part, Application/EDI-consent, BASE64, et le fichier tel quel", async () => {
    const message = monterMessage(
      "992521013@b2.investhk.fr",
      FICHIER,
      ENVELOPPE,
      await preparerFluxEnClair(octets, false),
    );
    const entetes = message.slice(0, message.indexOf("\r\n\r\n")).split("\r\n");

    assert.ok(entetes.includes("Content-Type: Application/EDI-consent"), "tout autre type vaut un 1040");
    assert.ok(entetes.includes("Content-Transfer-Encoding: BASE64"));
    assert.ok(entetes.includes("Content-Description: IRISTEST/B2"));
    assert.equal(
      entetes.filter((ligne) => /^Content-Type:/i.test(ligne)).length,
      1,
      "un seul Content-Type : pas de multipart",
    );
    assert.ok(!/pkcs7|multipart|Content-Disposition/i.test(message), "rien du chemin chiffré");
    assert.ok(
      !entetes.some((ligne) => /^X-SV_CHIFFREMENT:/i.test(ligne)),
      "sans identifiant de logiciel de chiffrement, l'en-tête est omis plutôt que vide",
    );

    const corps = message.slice(message.indexOf("\r\n\r\n") + 4).replace(/\s+/g, "");
    assert.deepEqual(new Uint8Array(Buffer.from(corps, "base64")), octets,
      "le corps porte les enregistrements bout à bout");
  });
});
