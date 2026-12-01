// =============================================================================
// L'enveloppe SMTP telle que le Frontal la lira.
//
// L'annexe A3-1 d'ETS-DT-001 décrit le message au champ près. Ces assertions la
// recopient : elles vérifient ce qui PART, pas ce que nous croyons produire.
//
// Deux formes coexistent, et c'est voulu. Le message chiffré suit A3-1 « cas 2 :
// single part » ; le message non chiffré sert la piste du § 6.9.2, deux des neuf
// tests « autres PS ». Aucune n'est un repli sur l'autre.
// =============================================================================

import { strict as assert } from "node:assert";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { before, describe, it } from "node:test";

import { depuisPem } from "../der.ts";
import { lireCertificat, lireListeRevocation } from "../x509.ts";
import type { Certificat, ListeRevocation } from "../x509.ts";
import { ChiffreurCms, decompresserGzip, type FluxChiffre, preparerFluxEnClair } from "../chiffrement.ts";
import { monterMessage } from "../smtp.ts";
import type { EnveloppeSmtp, FichierB2 } from "../transport.ts";

const PKI = process.env.TSF_TEST_PKI;
if (!PKI) throw new Error("TSF_TEST_PKI n'est pas défini.");
const BAL = process.env.TSF_TEST_BAL ?? "01996@996.01.rss.fr";

let destinataire: Certificat;
let autorites: Certificat[];
let lcr: ListeRevocation;

before(() => {
  const lit = (n: string) =>
    lireCertificat(depuisPem(readFileSync(join(PKI!, `${n}.crt`), "utf8"), "CERTIFICATE"));
  destinataire = lit("destinataire");
  autorites = [lit("racine"), lit("intermediaire")];
  lcr = lireListeRevocation(depuisPem(readFileSync(join(PKI!, "lcr.pem"), "utf8"), "X509 CRL"));
});

const FICHIER: FichierB2 = {
  batchId: "00000000-0000-0000-0000-000000000001",
  filename: "992521013_LOT-2026-001.b2",
  // Des enregistrements de 128 caractères, comme la norme : un fichier plus
  // court est refusé avant de partir.
  content: ["000TP992521013", "1992521013000348001"].map((e) => e.padEnd(128)).join("\n") + "\n",
  sha256: "a".repeat(64),
  fileId: "000001",
  recordCount: 2,
};

function enveloppe(surcharge: Partial<EnveloppeSmtp> = {}): EnveloppeSmtp {
  return {
    subject: "IR/992521013/20260903120000000001/00001",
    compostage: "20260903120000000001",
    contentDescription: "IRISTEST/B2",
    recipientAddress: BAL,
    isTest: true,
    encryptionSoftwareId: "",
    ...surcharge,
  };
}

async function chiffrer(compresser: boolean): Promise<FluxChiffre> {
  return await new ChiffreurCms().chiffrer({
    nomFichier: FICHIER.filename,
    contenu: new TextEncoder().encode(FICHIER.content),
    compresser,
    descriptionContenu: "IRISTEST/B2",
    certificat: destinataire,
    attendus: {
      sujetAttendu: { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" },
      adresseDestinataire: BAL,
      autorites,
      listeRevocation: lcr,
    },
  });
}

describe("Enveloppe chiffrée — annexe A3-1, cas single part", () => {
  it("porte les trois en-têtes de l'entité S/MIME", async () => {
    const message = monterMessage("emetteur@labo.local", FICHIER, enveloppe(), await chiffrer(false));
    assert.match(
      message,
      /Content-Type: application\/pkcs7-mime; smime-type=enveloped-data; name=smime\.p7m/,
    );
    assert.match(message, /Content-Transfer-Encoding: BASE64/);
    assert.match(message, /Content-Disposition: attachment; Filename=smime\.p7m/);
  });

  it("ne porte AUCUNE trace du fichier en clair", async () => {
    const message = monterMessage("emetteur@labo.local", FICHIER, enveloppe(), await chiffrer(false));
    assert.ok(
      !message.includes("992521013_LOT-2026-001.b2"),
      "le nom du fichier appartient à l'entité MIME intérieure, elle-même chiffrée",
    );
    assert.ok(!message.includes("1992521013000348001"), "le contenu du lot ne doit pas transparaître");
    assert.ok(!message.includes("multipart/mixed"), "une seule entité S/MIME, pas de multipart");
  });

  it("annonce la compression, et seulement quand elle a lieu", async () => {
    const sans = monterMessage("e@labo.local", FICHIER, enveloppe(), await chiffrer(false));
    assert.match(sans, /Content-Description: IRISTEST\/B2\r\n/);

    const avec = monterMessage("e@labo.local", FICHIER, enveloppe(), await chiffrer(true));
    assert.match(avec, /Content-Description: IRISTEST\/B2\/Z\r\n/);
  });

  it("omet X-SV_CHIFFREMENT tant que le GIE ne l'a pas attribué", async () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), await chiffrer(false));
    assert.ok(
      !message.includes("X-SV_CHIFFREMENT"),
      "un en-tête présent mais creux vaut moins que son absence",
    );
  });

  it("porte X-SV_CHIFFREMENT dès qu'il est attribué", async () => {
    const message = monterMessage(
      "e@labo.local",
      FICHIER,
      enveloppe({ encryptionSoftwareId: "LABO-0001" }),
      await chiffrer(false),
    );
    assert.match(message, /X-SV_CHIFFREMENT: LABO-0001\r\n/);
  });

  it("porte le sujet, le destinataire et un Message-ID bâti sur le compostage", async () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), await chiffrer(false));
    assert.match(message, /Subject: IR\/992521013\/20260903120000000001\/00001\r\n/);
    assert.match(message, new RegExp(`To: <${BAL.replace(".", "\\.")}>`));
    assert.match(message, /Message-ID: <20260903120000000001@labo\.local>/);
  });

  it("sépare les en-têtes du corps par une ligne vide, en CRLF", async () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), await chiffrer(false));
    assert.ok(message.includes("\r\n\r\n"), "une ligne vide clôt les en-têtes");
    assert.ok(!/[^\r]\n/.test(message), "toutes les fins de ligne sont des CRLF");
  });
});

describe("Enveloppe en clair — tests § 6.9.2 de VALID-PTV-001, sous GIE_VALIDATION", () => {
  const OCTETS = new TextEncoder().encode(FICHIER.content.replace(/\n/g, ""));
  const corps = (message: string) => {
    const b64 = message.slice(message.indexOf("\r\n\r\n") + 4).replace(/\s+/g, "");
    return new Uint8Array(Buffer.from(b64, "base64"));
  };

  it("single part : l'entité MIME de l'annexe A3-1, rien d'autre", async () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe({ encryptionSoftwareId: "TESTTSF" }),
      await preparerFluxEnClair(OCTETS, false));
    const entetes = message.slice(0, message.indexOf("\r\n\r\n")).split("\r\n");
    assert.ok(entetes.includes("Content-Type: Application/EDI-consent"), "le 1040 rejette tout autre type");
    assert.ok(entetes.includes("Content-Transfer-Encoding: BASE64"));
    assert.ok(entetes.includes("Content-Description: IRISTEST/B2"));
    assert.ok(entetes.includes("X-SV_CHIFFREMENT: TESTTSF"));
    assert.equal(entetes.filter((l) => /^Content-Type:/i.test(l)).length, 1, "un seul Content-Type : pas de multipart");
    assert.ok(!/pkcs7|multipart|Content-Disposition/i.test(message));
    assert.deepEqual(corps(message), OCTETS, "le corps porte les enregistrements bout à bout");
  });

  it("compressé : GZIP avant l'encapsulation, et « /Z » dans la description", async () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), await preparerFluxEnClair(OCTETS, true));
    assert.match(message, /Content-Description: IRISTEST\/B2\/Z\r\n/);
    const gz = corps(message);
    assert.deepEqual([gz[0], gz[1]], [0x1f, 0x8b], "en-tête GZIP de la RFC 1952");
    assert.deepEqual(await decompresserGzip(gz), OCTETS);
  });
});

describe("Enveloppe non chiffrée hors campagne", () => {
  it("reste un multipart portant le fichier", () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), null);
    assert.match(message, /Content-Type: multipart\/mixed; boundary=/);
    assert.match(message, /Content-Disposition: attachment; filename="992521013_LOT-2026-001\.b2"/);
    assert.ok(!message.includes("pkcs7-mime"), "rien n'est chiffré sur cette piste");
  });

  it("n'annonce jamais de compression : elle n'a pas lieu ici", () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), null);
    assert.match(message, /Content-Description: IRISTEST\/B2\r\n/);
    assert.ok(!message.includes("IRISTEST/B2/Z"));
  });
});

describe("Protection du dialogue SMTP", () => {
  it("double un point en début de ligne", () => {
    // Un point seul en début de ligne termine les données : une ligne du corps
    // qui commence par un point couperait le message en deux.
    const fichier: FichierB2 = {
      ...FICHIER,
      content: [".ligne piegeuse", "autre"].map((e) => e.padEnd(128)).join("\n") + "\n",
    };
    const message = monterMessage("e@labo.local", fichier, enveloppe(), null, {
      "X-Essai": ".valeur",
    });
    assert.ok(!/\r\n\.[^.\r]/.test(message), "aucune ligne du message ne commence par un point seul");
  });

  it("réduit un en-tête supplémentaire multiligne à une seule ligne", () => {
    const message = monterMessage("e@labo.local", FICHIER, enveloppe(), null, {
      "X-Essai": "avant\r\naprès",
    });
    assert.match(message, /X-Essai: avant après\r\n/);
  });
});
