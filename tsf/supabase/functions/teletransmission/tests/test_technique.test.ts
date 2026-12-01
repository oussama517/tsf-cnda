// =============================================================================
// Le test technique CNDA : seul l'émetteur change, rien ne part qui ne
// pourrait être consigné, et un reçu ne se perd pas.
//
// Une base et un transport de papier notent ce qu'on leur demande : la remise
// d'un lot réel (`envoi.ts`) n'est pas en cause ici, et n'est pas modifiée.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { type BaseTestTechnique, ecartAlteration, EMETTEUR_ALTERE, envoyerTestTechnique } from "../testTechnique.ts";
import type { EnveloppeSmtp, FichierB2, RecuTransmission, TransportProvider } from "../transport.ts";

const TETE = "000" + "00" + "00000992521013" + "".padEnd(109, " ");
const TETE_ALTEREE = TETE.slice(0, 5) + EMETTEUR_ALTERE + TETE.slice(19);
const CORPS = ["1".padEnd(128, " "), "999".padEnd(128, " ")];

const ORIGINE: FichierB2 = {
  batchId: "lot-t",
  filename: "992521013_LOT-2026-012.b2",
  content: [TETE, ...CORPS].join("\n"),
  sha256: "origine",
  fileId: "012",
  recordCount: 3,
};

const ENVELOPPE: EnveloppeSmtp = {
  subject: "IR/00000992521013/2026091818000012345/00001",
  compostage: "2026091818000012345",
  contentDescription: "IRISTEST/B2",
  recipientAddress: "01348@348.01.rss.fr",
  isTest: true,
  encryptionSoftwareId: "",
} as EnveloppeSmtp;

const ACCEPTE: RecuTransmission = { accepte: true, remoteMessageId: "250 2.0.0 Ok: queued as T1", errorCode: "", errorMessage: "" };

function banc(options: { contenu?: string; refus?: Error; journal?: Error; nom?: TransportProvider["nom"] } = {}) {
  const appels: string[] = [];
  let remis: FichierB2 | null = null;
  const base: BaseTestTechnique = {
    fichierDuLot: () => Promise.resolve(ORIGINE),
    fichierTestTechnique: () => Promise.resolve({
      filename: "992521013_LOT-2026-012-TECH.b2",
      content: options.contenu ?? [TETE_ALTEREE, ...CORPS].join("\n"),
      recordCount: 3,
      alteredFrom: "00000992521013",
    }),
    enveloppeDuLot: () => Promise.resolve(ENVELOPPE),
    verifierTestTechnique: (_lot, sujet) => {
      appels.push(`verifier ${sujet}`);
      return options.refus ? Promise.reject(options.refus) : Promise.resolve();
    },
    journaliserTestTechnique: (_lot, recu) => {
      appels.push(`journaliser ${recu.accepte ? "accepte" : "erreur"}`);
      return options.journal ? Promise.reject(options.journal) : Promise.resolve();
    },
  };
  const transport: TransportProvider = {
    nom: options.nom ?? "smtp_cnda",
    sendB2: (fichier) => {
      remis = fichier;
      appels.push("remettre");
      return Promise.resolve(ACCEPTE);
    },
    pollReturns: () => Promise.resolve([]),
  };
  return { base, transport, appels, remis: () => remis };
}

describe("L'altération est exactement celle du cahier", () => {
  it("accepte XXXXXXXXXXXXXX en positions 6 à 19, et rien d'autre de changé", () => {
    assert.equal(ecartAlteration(ORIGINE.content, [TETE_ALTEREE, ...CORPS].join("\n")), null);
  });
  it("refuse un en-tête sans l'émetteur altéré", () => {
    assert.match(ecartAlteration(ORIGINE.content, ORIGINE.content) ?? "", /positions 6 à 19/);
  });
  it("refuse une autre zone du type 000 modifiée", () => {
    const autre = TETE_ALTEREE.slice(0, 60) + "Z" + TETE_ALTEREE.slice(61);
    assert.match(ecartAlteration(ORIGINE.content, [autre, ...CORPS].join("\n")) ?? "", /hors des positions 6 à 19/);
  });
  it("refuse un enregistrement suivant modifié", () => {
    const corps = ["2".padEnd(128, " "), CORPS[1]];
    assert.match(ecartAlteration(ORIGINE.content, [TETE_ALTEREE, ...corps].join("\n")) ?? "", /qui suivent/);
  });
});

describe("La remise du test technique", () => {
  it("vérifie, remet le fichier altéré sous le nom et le sujet du lot, puis consigne", async () => {
    const { base, transport, appels, remis } = banc();
    const reponse = await envoyerTestTechnique(base, transport, "lot-t", false);
    assert.equal(reponse.statut, 200);
    assert.deepEqual(appels, [`verifier ${ENVELOPPE.subject}`, "remettre", "journaliser accepte"]);
    const fichier = remis();
    assert.ok(fichier);
    assert.equal(fichier.filename, ORIGINE.filename, "le nom de fichier reste celui du lot");
    assert.equal(fichier.content.split("\n")[0].slice(5, 19), EMETTEUR_ALTERE);
    assert.notEqual(fichier.sha256, ORIGINE.sha256);
    assert.equal(reponse.corps.emetteurReel, "00000992521013");
    assert.equal(reponse.corps.consigne, true);
  });

  it("ne remet rien si l'altération n'est pas celle du cahier", async () => {
    const { base, transport, appels } = banc({ contenu: ORIGINE.content });
    const reponse = await envoyerTestTechnique(base, transport, "lot-t", false);
    assert.equal(reponse.statut, 422);
    assert.deepEqual(appels, []);
  });

  it("ne remet rien si la base refuserait de consigner", async () => {
    const { base, transport, appels } = banc({ refus: new Error('{"hint":"technical_test_batch_not_fresh"}') });
    const reponse = await envoyerTestTechnique(base, transport, "lot-t", false);
    assert.equal(reponse.statut, 422);
    assert.deepEqual(appels, [`verifier ${ENVELOPPE.subject}`]);
  });

  it("rend le reçu entier si la consignation échoue après la remise", async () => {
    const { base, transport } = banc({ journal: new Error("coupure") });
    const reponse = await envoyerTestTechnique(base, transport, "lot-t", false);
    assert.equal(reponse.statut, 500);
    assert.equal(reponse.corps.remoteMessageId, ACCEPTE.remoteMessageId);
    assert.equal(reponse.corps.consigne, false);
    assert.match(String(reponse.corps.consigne_a_faire), /ne pas renvoyer/);
  });

  it("refuse un autre transport que le Frontal, et un flux chiffré", async () => {
    const manuel = banc({ nom: "manuel" });
    assert.equal((await envoyerTestTechnique(manuel.base, manuel.transport, "lot-t", false)).statut, 409);
    const chiffre = banc();
    assert.equal((await envoyerTestTechnique(chiffre.base, chiffre.transport, "lot-t", true)).statut, 409);
    assert.deepEqual([...manuel.appels, ...chiffre.appels], []);
  });
});
