// =============================================================================
// Les octets qui partent : des enregistrements de 128 octets, bout à bout.
//
// Le 15/09/2026, le frontal de Validation a déchiffré notre flux puis rejeté le
// fichier : message de service 2030 « Erreur de séquencement dans les types »,
// OFFSET=128, type d'enregistrement vide. À l'octet 128 se trouvait le saut de
// ligne qui séparait, en base, le type 000 du type 1.
//
// Ces tests lisent ce qui PART — le clair que rend OpenSSL, le base 64 du
// message non chiffré — et non ce que nous croyons produire.
// =============================================================================

import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { before, describe, it } from "node:test";

import { depuisPem } from "../der.ts";
import { lireCertificat } from "../x509.ts";
import type { Certificat } from "../x509.ts";
import { DirectCndaSmtpTransport, monterMessage } from "../smtp.ts";
import {
  type CertificatSelectionne,
  type EnveloppeSmtp,
  type FichierB2,
  FichierMalForme,
  LONGUEUR_ENREGISTREMENT,
  octetsTransmis,
} from "../transport.ts";

const PKI = process.env.TSF_TEST_PKI;
if (!PKI) throw new Error("TSF_TEST_PKI n'est pas défini.");
const BAL = process.env.TSF_TEST_BAL ?? "01996@996.01.rss.fr";

// Le lot 007 du 15/09/2026, en-tête et fin tels que le frontal les a reçus.
const T000 = "000TP00000992521013      CT00000001000996      TR007   260915B2  B2               128      TSF - HK INVEST";
const T1 = "1992521013000   996007       HK INVEST                               01260915 B21000000E";
const T999 = "999TP00000992521013      CT00000001000996      TR007   00000003                   001";
const ENREGISTREMENTS = [T000, T1, T999].map((e) => e.padEnd(LONGUEUR_ENREGISTREMENT));

function fichier(content: string): FichierB2 {
  return {
    batchId: "00000000-0000-0000-0000-000000000007",
    filename: "992521013_LOT-2026-007.b2",
    content,
    sha256: "c".repeat(64),
    fileId: "007",
    recordCount: 3,
  };
}

const CONSERVE = fichier(ENREGISTREMENTS.join("\n") + "\n");
const ATTENDU = ENREGISTREMENTS.join("");

const ENVELOPPE: EnveloppeSmtp = {
  subject: "IR/00000992521013/2026091519295291755/00001",
  compostage: "2026091519295291755",
  contentDescription: "IRISTEST/B2",
  recipientAddress: BAL,
  isTest: true,
  encryptionSoftwareId: "TESTTSF",
};

function texte(octets: Uint8Array): string {
  return new TextDecoder().decode(octets);
}

describe("Les enregistrements partent bout à bout", () => {
  it("n'insère aucun séparateur : l'octet 128 est le type du deuxième enregistrement", () => {
    const octets = octetsTransmis(CONSERVE);
    assert.equal(octets.length, 3 * LONGUEUR_ENREGISTREMENT);
    assert.equal(texte(octets), ATTENDU);
    // Là où le frontal a lu un type vide : il doit y lire « 1 ».
    assert.equal(String.fromCharCode(octets[128]), "1");
    assert.equal(texte(octets.slice(256, 259)), "999");
    assert.ok(!octets.includes(0x0a) && !octets.includes(0x0d), "ni LF ni CR sur le fil");
  });

  it("lit indifféremment LF ou CRLF, avec ou sans saut final", () => {
    for (const content of [
      ENREGISTREMENTS.join("\n"),
      ENREGISTREMENTS.join("\r\n") + "\r\n",
      ENREGISTREMENTS.join("\n") + "\n",
    ]) {
      assert.equal(texte(octetsTransmis(fichier(content))), ATTENDU);
    }
  });

  it("refuse un enregistrement trop court, en le nommant", () => {
    const court = [ENREGISTREMENTS[0], ENREGISTREMENTS[1].slice(0, 127), ENREGISTREMENTS[2]].join("\n");
    assert.throws(() => octetsTransmis(fichier(court)), (e: unknown) => {
      assert.ok(e instanceof FichierMalForme);
      assert.match((e as Error).message, /n° 2 fait 127 octets/);
      return true;
    });
  });

  it("refuse un caractère accentué, qui ferait 129 octets", () => {
    const accent = [ENREGISTREMENTS[0], ENREGISTREMENTS[1].replace("HK INVEST ", "HK INVESTÉ"), ENREGISTREMENTS[2]];
    assert.equal(accent[1].length, LONGUEUR_ENREGISTREMENT, "128 caractères…");
    assert.throws(() => octetsTransmis(fichier(accent.join("\n"))), /n° 2 fait 129 octets/);
  });

  it("refuse une ligne vide au milieu, et un fichier vide", () => {
    const trou = [ENREGISTREMENTS[0], "", ENREGISTREMENTS[2]].join("\n");
    assert.throws(() => octetsTransmis(fichier(trou)), /n° 2 fait 0 octets/);
    assert.throws(() => octetsTransmis(fichier("")), /aucun enregistrement/);
  });
});

describe("Ce que lit le frontal", () => {
  let destinataire: Certificat;
  let autorites: Certificat[];

  before(() => {
    const lit = (n: string) =>
      lireCertificat(depuisPem(readFileSync(join(PKI!, `${n}.crt`), "utf8"), "CERTIFICATE"));
    destinataire = lit("destinataire");
    autorites = [lit("racine"), lit("intermediaire")];
  });

  function enBase64(o: Uint8Array): string {
    let b = "";
    for (const x of o) b += String.fromCharCode(x);
    return btoa(b);
  }

  function transport(): DirectCndaSmtpTransport {
    const config = {
      environnement: "CNDA_TEST",
      smtp: {
        host: "labo", port: 25, username: "u", password: "p",
        expediteur: "992521013@labo.local", chiffrement: "aucun",
      },
      pop3: {
        host: "labo", port: 110, username: "u", password: "p",
        chiffrement: "aucun", supprimerApresReleve: false,
      },
      chiffrementContenu: {
        mode: "cms",
        sujetAttendu: { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" },
        compresser: false,
      },
    } as never;
    const selection: CertificatSelectionne = {
      certificateId: "11111111-1111-1111-1111-111111111111",
      derBase64: enBase64(destinataire.der),
      autoritesBase64: autorites.map((a) => enBase64(a.der)),
      crlBase64: enBase64(depuisPem(readFileSync(join(PKI!, "lcr.pem"), "utf8"), "X509 CRL")),
      empreinte: "EMPREINTE-DE-LABO",
      serie: destinataire.serie,
      bal: BAL,
      sourceRevocation: "liste de révocation de laboratoire",
      retenu: true,
      motif: "Certificat de laboratoire.",
    };
    return new DirectCndaSmtpTransport(config, () => Promise.resolve(selection));
  }

  it("flux chiffré : OpenSSL rend les enregistrements bout à bout", async () => {
    const resultat = await transport().chiffrerPourEnvoi(CONSERVE, ENVELOPPE);
    assert.ok(resultat, "le mode cms doit produire un flux chiffré");

    const chemin = join(PKI!, "octets_transmis.p7m");
    writeFileSync(chemin, resultat!.flux.cmsDer);
    const clair = execFileSync("openssl", [
      "cms", "-decrypt", "-inform", "DER", "-in", chemin,
      "-inkey", join(PKI!, "destinataire.key"),
      "-recip", join(PKI!, "destinataire.crt"),
    ]).toString("latin1");

    // L'entité MIME intérieure : en-têtes, ligne vide, fichier en base 64.
    const corps = Buffer.from(clair.slice(clair.indexOf("\r\n\r\n") + 4).replace(/\s+/g, ""), "base64");
    assert.equal(corps.toString("latin1"), ATTENDU);
    assert.equal(String.fromCharCode(corps[128]), "1");
  });

  it("flux non chiffré : la pièce jointe porte les mêmes octets", () => {
    // En-têtes du message, en-têtes de la partie, puis le base 64 du fichier.
    const base64 = monterMessage("992521013@labo.local", CONSERVE, ENVELOPPE, null).split("\r\n\r\n")[2];
    assert.equal(Buffer.from(base64.replace(/\s+/g, ""), "base64").toString("latin1"), ATTENDU);
  });
});
