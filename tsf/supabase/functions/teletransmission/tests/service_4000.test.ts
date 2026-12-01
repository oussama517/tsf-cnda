// =============================================================================
// Le message de service 4000, de la boîte de retour jusqu'à la base.
//
// POURQUOI CE TEST EXISTE
//
// Les tests 6.9.1.2 et 6.9.1.4 de VALID-PTV-001 v1.06 chiffrent volontairement
// avec un certificat révoqué : le frontal doit répondre par un message de
// service 4000 « Flux chiffré en erreur ». Or la relève ne transmettait à la
// base que le brut et un nom de fichier — et un message de service se
// reconnaît par ses en-têtes (ETS-DT-001 RG_PR600 à 602), pas par son nom. Le
// 4000 entrait en « inconnu », et les deux tests ne pouvaient pas se boucler.
//
// Les messages ci-dessous sont FICTIFS. Ils reprennent la structure de
// l'exemple de l'annexe A3-2 d'ETS-DT-001 — « Exemple de message de service de
// rejet de fichier » — avec le type et le code d'un rejet de chiffrement.
// =============================================================================

import { strict as assert } from "node:assert";
import { afterEach, beforeEach, describe, it } from "node:test";

import { extraireEntetes } from "../entetes.ts";
import { BaseTsf } from "../db.ts";

/** Le sujet du message aller, tel que b2_smtp_envelope() le compose. */
const SUJET_ALLER = "IR/2026/20260914101010000001/00001";

/** Annexe A3-2, cas 2 : « single part ». Les en-têtes dans l'ordre de l'exemple. */
const SINGLE_PART = [
  "Date: Mon, 14 Sep 2026 10:15:12 +0200",
  "Message-Id: <IR/2026/20260914101512000042/4000@frontal-vl>",
  `In-Reply-To: ${SUJET_ALLER}`,
  "Subject: IR/2026/20260914101512000042/4000",
  "From: 02997@997.02.rss.fr",
  "To: emetteur@exemple.invalid",
  "Content-Type: Application/EDI-consent",
  "Content-Description: SERVICE/REJET_CHIFFREMENT",
  "Content-Transfer-Encoding: BASE64",
  "MIME-Version: 1.0",
  "",
  "Q09ERV9SRUpFVCA9IDQwMDA=",
].join("\n");

/** Annexe A3-2, cas 1 : « multipart/mixed ». La description est dans la partie. */
const MULTIPART = [
  "Date: Mon, 14 Sep 2026 10:15:12 +0200",
  `In-Reply-To: <${SUJET_ALLER}>`,
  "Message-ID: <IR/2026/20260914101512000043/4000@frontal-vl>",
  "Subject: IR/2026/20260914101512000043/4000",
  "From: 02997@997.02.rss.fr",
  "To: emetteur@exemple.invalid",
  "MIME-Version: 1.0",
  'Content-Type: multipart/mixed; boundary="=_limite_4000"',
  "",
  "Préambule quelconque.",
  "--=_limite_4000",
  "Content-Type: application/EDI-Consent",
  "Content-Transfer-Encoding: BASE64",
  "Content-Description: SERVICE/REJET_CHIFFREMENT",
  "",
  "Q09ERV9SRUpFVCA9IDQwMDA=",
  "--=_limite_4000--",
].join("\r\n");

describe("Les en-têtes d'un message de service (ETS-DT-001 A3-2)", () => {
  it("se lisent dans un message « single part »", () => {
    const e = extraireEntetes(SINGLE_PART);
    assert.equal(e["Content-Description"], "SERVICE/REJET_CHIFFREMENT", "RG_PR600");
    assert.equal(e["Subject"], "IR/2026/20260914101512000042/4000");
    assert.equal(e["Subject"].split("/")[3], "4000", "RG_PR602 : code rejet au 4e sous-champ");
    assert.equal(e["In-Reply-To"], SUJET_ALLER, "RG_PR601 : le sujet du message aller");
    assert.equal(e["Content-Type"], "Application/EDI-consent");
    assert.equal(e["Message-ID"], "<IR/2026/20260914101512000042/4000@frontal-vl>",
      "« Message-Id » de l'exemple prend la graphie que lit la base");
  });

  it("se lisent dans un message « multipart », description comprise", () => {
    const e = extraireEntetes(MULTIPART);
    assert.equal(e["Content-Description"], "SERVICE/REJET_CHIFFREMENT",
      "la description de la première partie doit remonter");
    assert.match(e["Content-Type"], /^multipart\/mixed/,
      "le type reste celui du message : c'est lui qui distingue un avis d'acheminement");
    assert.equal(e["In-Reply-To"], SUJET_ALLER, "les chevrons d'un relais ne font pas manquer le rattachement");
  });

  it("recollent un sujet plié par un relais", () => {
    const plie = SINGLE_PART.replace(
      "Subject: IR/2026/20260914101512000042/4000",
      "Subject: IR/2026/\n 20260914101512000042/4000",
    );
    // Le pliage insère un blanc ; le sous-champ reste lisible une fois recollé.
    assert.equal(extraireEntetes(plie)["Subject"], "IR/2026/ 20260914101512000042/4000");
  });

  it("ne lisent jamais le corps comme un en-tête", () => {
    const piege = SINGLE_PART.replace("Q09ERV9SRUpFVCA9IDQwMDA=", "Subject: IR/0/0/9999");
    assert.equal(extraireEntetes(piege)["Subject"], "IR/2026/20260914101512000042/4000");
  });

  it("gardent le premier champ quand un relais en ajoute un second", () => {
    const double = SINGLE_PART.replace("MIME-Version: 1.0", "MIME-Version: 1.0\nSubject: autre chose");
    assert.equal(extraireEntetes(double)["Subject"], "IR/2026/20260914101512000042/4000");
  });

  it("ignorent la casse des noms, sans toucher aux valeurs", () => {
    const e = extraireEntetes("content-description: service/rejet_chiffrement\nSUBJECT: a/b/c/4000\n\nx");
    assert.equal(e["Content-Description"], "service/rejet_chiffrement");
    assert.equal(e["Subject"], "a/b/c/4000");
  });

  it("ne retiennent que les en-têtes utiles au classement", () => {
    const e = extraireEntetes("Received: from relais\nX-OriginalArrivalTime: 10 Dec 2010\nSubject: s\n\nx");
    assert.deepEqual(Object.keys(e), ["Subject"]);
  });

  it("rendent un objet vide pour un contenu sans en-tête, sans lever", () => {
    assert.deepEqual(extraireEntetes("000TP992521013"), {});
    assert.deepEqual(extraireEntetes(""), {});
  });

  it("laissent passer un avis d'acheminement tel que la base l'attend", () => {
    const dsn = [
      "Subject: Delivery Status Notification (Failure)",
      `In-Reply-To: ${SUJET_ALLER}`,
      "Content-Type: multipart/report; report-type=delivery-status; boundary=b1",
      "",
      "--b1",
      "Content-Type: text/plain",
      "",
      "Action: failed",
    ].join("\n");
    const e = extraireEntetes(dsn);
    assert.match(e["Content-Type"], /multipart\/report.*delivery-status/);
    assert.equal(e["Content-Description"], undefined, "un avis n'a pas de description de contenu");
  });
});

// -----------------------------------------------------------------------------
// Ce qui part vers la base.
// -----------------------------------------------------------------------------

const ENV: Record<string, string> = {
  SUPABASE_URL: "https://projet.exemple.invalid",
  SUPABASE_ANON_KEY: "cle-anonyme-de-laboratoire",
};

let corps: Record<string, unknown> | null = null;
const fetchOrigine = globalThis.fetch;

beforeEach(() => {
  corps = null;
  globalThis.fetch = ((_url: string, init: RequestInit = {}) => {
    corps = JSON.parse(String(init.body));
    return Promise.resolve(new Response(
      JSON.stringify({ id: "r1", kind: "message_service", reference: "4000" }),
      { status: 200 },
    ));
  }) as typeof fetch;
});

afterEach(() => {
  globalThis.fetch = fetchOrigine;
});

describe("L'enregistrement d'un retour relevé", () => {
  it("transmet le sujet aller et les en-têtes à import_return_file", async () => {
    const base = new BaseTsf("jeton-utilisateur", (n) => ENV[n]);
    const entetes = extraireEntetes(SINGLE_PART);
    await base.enregistrerRetour("IR/2026/20260914101512000042/4000", SINGLE_PART, entetes);

    assert.ok(corps);
    assert.equal(corps!["p_in_reply_to"], SUJET_ALLER, "RG_PR601 : de quoi rattacher le 4000 à son lot");
    assert.deepEqual(corps!["p_headers"], entetes);
    assert.equal(corps!["p_content"], SINGLE_PART, "le brut part intact : c'est la pièce du dossier");
    assert.equal(corps!["p_kind"], null, "la nature reste décidée par la base");
  });

  it("sans en-têtes, garde le comportement antérieur", async () => {
    const base = new BaseTsf("jeton-utilisateur", (n) => ENV[n]);
    await base.enregistrerRetour("retour_2111.txt", "contenu");
    assert.equal(corps!["p_in_reply_to"], "");
    assert.deepEqual(corps!["p_headers"], {});
  });
});
