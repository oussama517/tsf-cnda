// =============================================================================
// Les signatures SHA-1 : admises sous GIE_VALIDATION, et nulle part ailleurs.
//
// POURQUOI CE TEST EXISTE
//
// Le 14/09/2026, les certificats réels du frontal de Validation ont été lus sur
// l'annuaire OSI (VALID-PTV-001 v1.06 § 5.5) : l'AC racine de test, l'AC
// FACTURATION-TEST, les certificats de 01996 et 02997 et la liste de
// révocation sont tous signés en sha1WithRSAEncryption. TSF supposait SHA-256
// et refusait la chaîne ; OpenSSL la validait.
//
// La tolérance est CONFINÉE au profil GIE_VALIDATION : en recette CNDA comme en
// production, une signature SHA-1 reste refusée, exactement comme avant.
//
// La PKI est de laboratoire, fabriquée en SHA-1 par make_test_pki.sh : aucun
// certificat du GIE n'entre dans le dépôt.
// =============================================================================

import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, before, describe, it } from "node:test";

import type { ConfigTransport } from "../config.ts";
import { ChiffrementRefuse } from "../chiffrement.ts";
import { depuisPem } from "../der.ts";
import { DirectCndaSmtpTransport } from "../smtp.ts";
import type { CertificatSelectionne, EnveloppeSmtp, FichierB2 } from "../transport.ts";
import { lireCertificat, lireListeRevocation, verifierCertificat } from "../x509.ts";

const BAL = "01996@996.01.rss.fr";
const SCRIPT_PKI = join(dirname(fileURLToPath(import.meta.url)), "../../../scripts/make_test_pki.sh");
let pki = "";

const pem = (nom: string, etiquette = "CERTIFICATE") => depuisPem(readFileSync(join(pki, nom), "utf8"), etiquette);
const cert = (nom: string) => lireCertificat(pem(`${nom}.crt`));
const b64 = (o: Uint8Array) => Buffer.from(o).toString("base64");

before(() => {
  pki = mkdtempSync(join(tmpdir(), "tsf-pki-sha1-"));
  execFileSync(SCRIPT_PKI, [pki], { env: { ...process.env, TSF_TEST_DIGEST: "sha1" }, stdio: "ignore" });
  // Un certificat signé en RSA-PSS par la même autorité : algorithme que rien,
  // dans la chaîne du GIE, n'emploie.
  writeFileSync(join(pki, "pss.cnf"),
    `keyUsage=critical,digitalSignature,keyEncipherment,nonRepudiation\nsubjectAltName=email:${BAL}\n`);
  const ossl = (...a: string[]) => execFileSync("openssl", a, { cwd: pki, stdio: "ignore" });
  ossl("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "pss.key", "-out", "pss.csr",
    "-subj", `/C=FR/O=TSF-LABO/OU=AC-FACTURATION-LOCALE/CN=${BAL}`);
  ossl("x509", "-req", "-in", "pss.csr", "-CA", "intermediaire.crt", "-CAkey", "intermediaire.key",
    "-CAcreateserial", "-sha256", "-sigopt", "rsa_padding_mode:pss", "-days", "365",
    "-extfile", "pss.cnf", "-out", "pss.crt");
});
after(() => rmSync(pki, { recursive: true, force: true }));

const attendus = (admettreSha1?: boolean) => ({
  sujetAttendu: { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" },
  adresseDestinataire: BAL,
  autorites: [cert("racine"), cert("intermediaire")],
  listeRevocation: lireListeRevocation(pem("lcr.pem", "X509 CRL")),
  admettreSha1,
});

describe("Les six contrôles, face à une chaîne signée en SHA-1", () => {
  it("l'admettent sous le profil GIE_VALIDATION — les six contrôles passent", async () => {
    const c = cert("destinataire");
    assert.equal(c.algorithmeSignature, "1.2.840.113549.1.1.5", "sha1WithRSAEncryption");
    const v = await verifierCertificat(c, attendus(true));
    assert.deepEqual(v.echecs, []);
  });

  it("la refusent hors du profil, et disent pourquoi", async () => {
    const v = await verifierCertificat(cert("destinataire"), attendus(false));
    assert.deepEqual(v.echecs.map((e) => e.code), ["chaine_de_confiance"]);
    assert.match(v.echecs[0].message, /sha1WithRSAEncryption.*GIE_VALIDATION/);
    const parDefaut = await verifierCertificat(cert("destinataire"), attendus(undefined));
    assert.deepEqual(parDefaut.echecs.map((e) => e.code), ["chaine_de_confiance"], "le défaut est le refus");
  });

  it("refusent une signature altérée d'un octet, même sous le profil", async () => {
    const c = cert("destinataire");
    const signature = c.signature.slice();
    signature[10] ^= 0x01;
    const v = await verifierCertificat({ ...c, signature }, attendus(true));
    assert.ok(v.echecs.some((e) => e.code === "chaine_de_confiance"));
  });

  it("refusent tout algorithme hors liste, même sous le profil", async () => {
    const c = cert("pss");
    assert.equal(c.algorithmeSignature, "1.2.840.113549.1.1.10", "RSASSA-PSS");
    const v = await verifierCertificat(c, attendus(true));
    assert.ok(v.echecs.some((e) => e.code === "chaine_de_confiance"));
  });
});

// -----------------------------------------------------------------------------
// Le transport lit le profil dans sa configuration, et nulle part ailleurs.
// -----------------------------------------------------------------------------

const configuration = (environnement: ConfigTransport["environnement"]): ConfigTransport => ({
  environnement,
  smtp: { host: "labo", port: 25, username: "u", password: "p", expediteur: "emetteur@labo.invalid", chiffrement: "aucun" },
  pop3: { host: "labo", port: 110, username: "u", password: "p", chiffrement: "aucun", supprimerApresReleve: false },
  chiffrementContenu: { mode: "cms", sujetAttendu: { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" }, compresser: false },
});

const fichier: FichierB2 = {
  batchId: "b1", filename: "lot.b2", content: "000TP992521013" + " ".repeat(114) + "\n",
  sha256: "a".repeat(64), fileId: "001", recordCount: 1,
};
const enveloppe: EnveloppeSmtp = {
  subject: "IR/992521013/20260914101010000001/00001", compostage: "20260914101010000001",
  contentDescription: "IRISTEST/B2", recipientAddress: BAL, isTest: true, encryptionSoftwareId: "TESTTSF",
};
const selection = (): CertificatSelectionne => ({
  certificateId: "c1",
  derBase64: b64(pem("destinataire.crt")),
  autoritesBase64: [b64(pem("racine.crt")), b64(pem("intermediaire.crt"))],
  crlBase64: b64(pem("lcr.pem", "X509 CRL")),
  empreinte: "labo", serie: "labo", bal: BAL, sourceRevocation: "liste de laboratoire",
  retenu: true, motif: "",
});

describe("Le chiffrement à blanc du transport, selon TELETRANSMISSION_ENV", () => {
  it("chiffre sous GIE_VALIDATION", async () => {
    const t = new DirectCndaSmtpTransport(configuration("GIE_VALIDATION"), () => Promise.resolve(selection()));
    const r = await t.chiffrerPourEnvoi(fichier, enveloppe);
    assert.ok(r && r.flux.cmsDer.length > 0);
  });

  for (const environnement of ["CNDA_TEST", "PRODUCTION"] as const) {
    it(`refuse sous ${environnement} : rien ne change hors de la campagne`, async () => {
      const t = new DirectCndaSmtpTransport(configuration(environnement), () => Promise.resolve(selection()));
      await assert.rejects(
        t.chiffrerPourEnvoi(fichier, enveloppe),
        (e: unknown) =>
          e instanceof ChiffrementRefuse && e.echecs.some((x) => x.code === "chaine_de_confiance" && /GIE_VALIDATION/.test(x.message)),
      );
    });
  }
});
