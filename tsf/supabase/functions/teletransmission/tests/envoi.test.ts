// =============================================================================
// La remise d'un lot : rien ne part qui ne pourrait être consigné, et un reçu
// ne se perd plus.
//
// Le 18/09/2026, le relais a accepté LOT-2026-001, la consignation a échoué, et
// la réponse n'a rendu qu'une erreur : le « 250 » et le compostage étaient
// perdus. Ces tests rejouent cet enchaînement avec une base et un transport de
// papier, qui notent ce qu'on leur demande.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { type BaseEnvoi, envoyerLot } from "../envoi.ts";
import type { EnveloppeSmtp, FichierB2, RecuTransmission, TransportProvider } from "../transport.ts";

const FICHIER: FichierB2 = {
  batchId: "lot-1",
  filename: "992521013_LOT-2026-001.b2",
  content: "000".padEnd(128, " "),
  sha256: "228edc0c88c1530eaecabbb239ebe7266382ef23977399027a2b68890aec8442",
  fileId: "001",
  recordCount: 10,
  totalCents: 1300,
  isTest: true,
} as FichierB2;

const ENVELOPPE: EnveloppeSmtp = {
  subject: "IR/00000992521013/2026091807345812345/00001",
  compostage: "2026091807345812345",
  contentDescription: "IRISTEST/B2",
  recipientAddress: "01348@348.01.rss.fr",
  isTest: true,
  encryptionSoftwareId: "",
} as EnveloppeSmtp;

const ACCEPTE: RecuTransmission = {
  accepte: true,
  remoteMessageId: "250 2.0.0 Ok: queued as 4F3A2B1C",
  errorCode: "",
  errorMessage: "",
};

function banc(options: { consignable?: Error; journal?: Error; anomalies?: Array<{ code: string; severity: string; message: string }> } = {}) {
  const appels: string[] = [];
  const base: BaseEnvoi = {
    controlerAvantEnvoi: () => Promise.resolve(options.anomalies ?? []),
    fichierDuLot: () => Promise.resolve(FICHIER),
    enveloppeDuLot: () => Promise.resolve(ENVELOPPE),
    verifierConsignable: (_lot, _transport, sujet, chiffre) => {
      appels.push(`verifier ${sujet} chiffre=${chiffre}`);
      return options.consignable ? Promise.reject(options.consignable) : Promise.resolve();
    },
    journaliserTentative: () => {
      appels.push("journaliser");
      return options.journal ? Promise.reject(options.journal) : Promise.resolve();
    },
  };
  const transport: TransportProvider = {
    nom: "smtp_cnda",
    sendB2: () => {
      appels.push("remettre");
      return Promise.resolve(ACCEPTE);
    },
    pollReturns: () => Promise.resolve([]),
  };
  return { base, transport, appels };
}

const REFUS_BASE = new Error(
  'check_transmission_recordable : 400 {"code":"23514","hint":"encryption_id_unassigned"}',
);

describe("Avant la remise : la base consignerait-elle cet envoi ?", () => {
  it("demande, avec le sujet qui partira et le mode de chiffrement du transport", async () => {
    const { base, transport, appels } = banc();
    await envoyerLot(base, transport, "lot-1", false);
    assert.deepEqual(appels, [`verifier ${ENVELOPPE.subject} chiffre=false`, "remettre", "journaliser"]);
  });

  it("si la base refuserait, RIEN n'est remis au transport — c'est l'incident du 18/09 évité", async () => {
    const { base, transport, appels } = banc({ consignable: REFUS_BASE });
    const { statut, corps } = await envoyerLot(base, transport, "lot-1", false);
    assert.equal(statut, 422);
    assert.equal(corps.envoye, false);
    assert.match(String(corps.erreur), /encryption_id_unassigned/);
    assert.ok(!appels.includes("remettre"), "le transport ne doit pas avoir été appelé");
  });

  it("un fichier en anomalie bloquante ne va pas jusqu'à la question", async () => {
    const { base, transport, appels } = banc({
      anomalies: [{ code: "file.width", severity: "error", message: "128" }],
    });
    const { statut } = await envoyerLot(base, transport, "lot-1", false);
    assert.equal(statut, 422);
    assert.deepEqual(appels, []);
  });
});

describe("Après la remise : un reçu ne se perd plus", () => {
  it("consignation réussie : 200, reçu complet, compostage compris", async () => {
    const { base, transport } = banc();
    const { statut, corps } = await envoyerLot(base, transport, "lot-1", false);
    assert.equal(statut, 200);
    assert.equal(corps.consigne, true);
    assert.equal(corps.remoteMessageId, ACCEPTE.remoteMessageId);
    assert.equal(corps.compostage, ENVELOPPE.compostage);
    assert.equal(corps.sujet, ENVELOPPE.subject);
    assert.equal(corps.sha256, FICHIER.sha256);
  });

  it("consignation manquée : le 250, le sujet et le compostage sont rendus, et l'envoi n'est pas nié", async () => {
    const { base, transport } = banc({ journal: new Error("record_transmission_attempt : 500 panne") });
    const journal: string[] = [];
    const original = console.error;
    console.error = (ligne: string) => journal.push(ligne);
    try {
      const { statut, corps } = await envoyerLot(base, transport, "lot-1", false);
      assert.equal(statut, 500, "l'échec de consignation reste visible");
      assert.equal(corps.envoye, true, "le relais a accepté : l'envoi a eu lieu");
      assert.equal(corps.consigne, false);
      assert.equal(corps.remoteMessageId, ACCEPTE.remoteMessageId);
      assert.equal(corps.sujet, ENVELOPPE.subject);
      assert.equal(corps.compostage, ENVELOPPE.compostage);
      assert.match(String(corps.erreurConsignation), /panne/);
    } finally {
      console.error = original;
    }
    assert.equal(journal.length, 1, "le reçu est aussi écrit au journal de la fonction");
    const trace = JSON.parse(journal[0]);
    assert.equal(trace.evenement, "remise_non_consignee");
    assert.equal(trace.remoteMessageId, ACCEPTE.remoteMessageId);
    assert.equal(trace.sujet, ENVELOPPE.subject);
  });
});
