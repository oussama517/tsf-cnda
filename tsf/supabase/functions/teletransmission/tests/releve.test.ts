// =============================================================================
// Relève bornée, et sujets cités par les retours.
//
// La BAL sert la campagne GIE et la recette CNDA. Relever sous la société CNDA
// sans borne y importerait l'arriéré GIE — et l'identifiant de fichier « 001 »
// d'un retour GIE suffirait à le rattacher au LOT-2026-001 de la recette.
// =============================================================================

import { strict as assert } from "node:assert";
import { createHash } from "node:crypto";
import { describe, it } from "node:test";

import { apercuMessage, identifiantDeFile, preuvesDuLot, retenirDepuis, sujetsCites } from "../releve.ts";
import type { MessageRecu } from "../transport.ts";

const SUJET = "IR/00000992521013/2026091807345812345/00001";

function message(remoteId: string, date: string | undefined, corps = ""): MessageRecu {
  const entetes: Record<string, string> = date === undefined ? {} : { Date: date };
  return { remoteId, filename: `${remoteId}.eml`, rawContent: corps, entetes };
}

// Un avis de remise Postfix, RET=HDRS : les en-têtes de l'aller y figurent.
const AVIS = [
  "Date: Fri, 18 Sep 2026 07:35:04 +0000 (UTC)",
  "From: MAILER-DAEMON@mail.b2.investhk.fr (Mail Delivery System)",
  "Subject: Successful Mail Delivery Report",
  "Content-Type: multipart/report; report-type=delivery-status; boundary=\"B\"",
  "",
  "--B",
  "Content-Type: message/delivery-status",
  "",
  "Reporting-MTA: dns; mail.b2.investhk.fr",
  "X-Postfix-Queue-ID: 4F3A2B1C",
  "",
  "Final-Recipient: rfc822; 01348@348.01.rss.fr",
  "Action: relayed",
  "",
  "--B",
  "Content-Type: text/rfc822-headers",
  "",
  `Subject: ${SUJET}`,
  "Message-ID: <2026091807345812345@b2.investhk.fr>",
  "--B--",
].join("\r\n");

describe("La borne « depuis »", () => {
  const borne = new Date("2026-09-18T07:34:00Z");

  it("écarte l'arriéré GIE, antérieur à l'envoi CNDA", () => {
    const { retenus, ecartes } = retenirDepuis([
      message("gie-1", "Wed, 16 Sep 2026 08:57:00 +0000"),
      message("cnda-1", "Fri, 18 Sep 2026 07:35:04 +0000"),
    ], borne);
    assert.deepEqual(retenus.map((m) => m.remoteId), ["cnda-1"]);
    assert.deepEqual(ecartes, [{ remoteId: "gie-1", date: "Wed, 16 Sep 2026 08:57:00 +0000", motif: "antérieur à la borne" }]);
  });

  it("n'importe pas un message sans date lisible — et le nomme au lieu de le taire", () => {
    const { retenus, ecartes } = retenirDepuis([message("x", undefined), message("y", "pas une date")], borne);
    assert.deepEqual(retenus, []);
    assert.deepEqual(ecartes.map((e) => [e.remoteId, e.motif]), [
      ["x", "date absente ou illisible"],
      ["y", "date absente ou illisible"],
    ]);
  });

  it("retient un message daté exactement de la borne, fuseau compris", () => {
    const { retenus } = retenirDepuis([message("z", "Fri, 18 Sep 2026 09:34:00 +0200")], borne);
    assert.equal(retenus.length, 1);
  });
});

describe("Ce que citent les retours", () => {
  it("lit le sujet de l'aller dans les en-têtes repris par l'avis de remise", () => {
    assert.deepEqual(sujetsCites(AVIS), [SUJET]);
  });

  it("lit l'identifiant de file que rapporte Postfix, et rien s'il n'y est pas", () => {
    assert.equal(identifiantDeFile(AVIS), "4F3A2B1C");
    assert.equal(identifiantDeFile("Subject: rien"), "");
  });

  it("l'empreinte de l'aperçu est celle que calculera import_return_file", async () => {
    const apercu = await apercuMessage(message("cnda-1", "Fri, 18 Sep 2026 07:35:04 +0000", AVIS));
    assert.equal(apercu.sha256, createHash("sha256").update(AVIS, "utf8").digest("hex"));
    assert.deepEqual(apercu.sujetsCites, [SUJET]);
    assert.equal(apercu.identifiantDeFile, "4F3A2B1C");
  });

  it("ne garde que les sujets de CE lot : même émetteur, même nombre de factures", async () => {
    const autre = message("autre", "Fri, 18 Sep 2026 07:40:00 +0000",
      "In-Reply-To: IR/00000999999999/2026091807400000000/00001\r\nIn-Reply-To: IR/00000992521013/2026091807400000000/00002");
    const preuves = await preuvesDuLot(
      [message("cnda-1", "Fri, 18 Sep 2026 07:35:04 +0000", AVIS), autre],
      "IR/00000992521013/2026091899999999999/00001",
    );
    assert.deepEqual([...preuves.keys()], [SUJET]);
    assert.deepEqual(preuves.get(SUJET)?.map((p) => p.remoteId), ["cnda-1"]);
  });
});
