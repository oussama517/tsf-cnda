// =============================================================================
// Une seule source pour le certificat.
//
// Deux tests, de natures différentes.
//
// Le premier ne vérifie aucun comportement : il vérifie qu'il n'existe PAS de
// second chemin. C'est le seul qui empêche vraiment la régression — un test qui
// compare deux valeurs suppose deux sources, et c'est précisément ce qu'on a
// supprimé.
//
// Le second vérifie que le certificat retenu par le sélecteur est celui vers
// lequel l'objet CMS est réellement chiffré. Il ne se fie pas à la trace que
// notre propre code produit : il relit le DER de l'objet et en extrait le
// numéro de série du destinataire.
// =============================================================================

import { strict as assert } from "node:assert";
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { before, describe, it } from "node:test";

import { depuisPem, enfants, lire, lireEntierHex } from "../der.ts";
import { lireCertificat, lireListeRevocation } from "../x509.ts";
import type { Certificat, ListeRevocation } from "../x509.ts";
import { DirectCndaSmtpTransport } from "../smtp.ts";
import type { CertificatSelectionne, EnveloppeSmtp, FichierB2 } from "../transport.ts";

const ICI = dirname(fileURLToPath(import.meta.url));
const MODULE = join(ICI, "..");
const PKI = process.env.TSF_TEST_PKI;
if (!PKI) throw new Error("TSF_TEST_PKI n'est pas défini.");
const BAL = process.env.TSF_TEST_BAL ?? "01996@996.01.rss.fr";

// ---------------------------------------------------------------------------

describe("Aucun second chemin vers un certificat", () => {
  /** Les trois variables retirées. Les relire rouvrirait la divergence. */
  const INTERDITES = [
    "CHIFFREMENT_CERTIFICAT_DESTINATAIRE",
    "CHIFFREMENT_AUTORITES",
    "CHIFFREMENT_LISTE_REVOCATION",
  ];

  const sources = readdirSync(MODULE)
    .filter((n) => n.endsWith(".ts"))
    .map((n) => ({ nom: n, texte: readFileSync(join(MODULE, n), "utf8") }));

  it("lit bien les sources du transport", () => {
    assert.ok(sources.length >= 6, `seulement ${sources.length} fichier(s) trouvé(s)`);
    assert.ok(sources.some((s) => s.nom === "smtp.ts"));
    assert.ok(sources.some((s) => s.nom === "config.ts"));
  });

  for (const interdite of INTERDITES) {
    it(`n'emploie nulle part ${interdite}`, () => {
      // Le commentaire du .env.example a le droit de la nommer — il explique
      // justement qu'elle a disparu. Le CODE, non.
      const fautifs = sources.filter((s) => {
        const lignes = s.texte.split("\n");
        return lignes.some((l) =>
          l.includes(interdite) && !l.trimStart().startsWith("//") && !l.trimStart().startsWith("*")
        );
      });
      assert.deepEqual(
        fautifs.map((f) => f.nom),
        [],
        `${interdite} est encore lue : la seconde source serait rouverte`,
      );
    });
  }

  it("ne lit aucune variable d'environnement de forme certificat", () => {
    // Plus large que la liste ci-dessus : une variable NOUVELLE qui porterait
    // un certificat rouvrirait le même défaut sous un autre nom.
    const motif = /Deno\.env\.get\(\s*"([A-Z0-9_]*(?:CERTIFICAT|CERTIFICATE|AUTORITE|REVOCATION|PEM)[A-Z0-9_]*)"/g;
    const trouves: string[] = [];
    for (const s of sources) {
      for (const m of s.texte.matchAll(motif)) trouves.push(`${s.nom} → ${m[1]}`);
    }
    assert.deepEqual(trouves, [], "un certificat ne se lit que par le sélecteur en base");
  });

  it("le transport obtient son certificat par un résolveur injecté", () => {
    const smtp = readFileSync(join(MODULE, "smtp.ts"), "utf8");
    assert.match(smtp, /#certificatPour/, "le résolveur doit être un champ du transport");
    assert.match(
      smtp,
      /ChiffrementRefuse\(\s*\n?\s*"resolveur_absent"/,
      "sans résolveur, le transport doit refuser au lieu de se rabattre ailleurs",
    );
  });
});

// ---------------------------------------------------------------------------

describe("Le certificat retenu est celui qui chiffre", () => {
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
    content: ["000TP992521013", "1992521013000348001"].map((e) => e.padEnd(128)).join("\n") + "\n",
    sha256: "b".repeat(64),
    fileId: "000001",
    recordCount: 2,
  };

  const ENVELOPPE: EnveloppeSmtp = {
    subject: "IR/992521013/20260903120000000001/00001",
    compostage: "20260903120000000001",
    contentDescription: "IRISTEST/B2",
    recipientAddress: BAL,
    isTest: true,
    encryptionSoftwareId: "",
  };

  function enBase64(o: Uint8Array): string {
    let b = "";
    for (const x of o) b += String.fromCharCode(x);
    return btoa(b);
  }

  function config(mode: "cms" | "aucun" = "cms") {
    return {
      environnement: "CNDA_TEST",
      smtp: {
        host: "labo", port: 25, username: "u", password: "p",
        expediteur: "emetteur@labo.local", chiffrement: "aucun",
      },
      pop3: {
        host: "labo", port: 110, username: "u", password: "p",
        chiffrement: "aucun", supprimerApresReleve: false,
      },
      chiffrementContenu: {
        mode,
        sujetAttendu: { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" },
        compresser: false,
      },
    } as never;
  }

  function selection(surcharge: Partial<CertificatSelectionne> = {}): CertificatSelectionne {
    return {
      certificateId: "11111111-1111-1111-1111-111111111111",
      derBase64: enBase64(destinataire.der),
      autoritesBase64: autorites.map((a) => enBase64(a.der)),
      crlBase64: enBase64(depuisPem(readFileSync(join(PKI!, "lcr.pem"), "utf8"), "X509 CRL")),
      empreinte: "EMPREINTE-DE-LABO",
      serie: destinataire.serie,
      bal: BAL,
      sourceRevocation: "liste de révocation du 2026-09-03 (1 numéro(s))",
      retenu: true,
      motif: "Certificat de laboratoire.",
      ...surcharge,
    };
  }

  /** Le numéro de série du destinataire, relu DANS l'objet CMS produit. */
  function serieDuDestinataire(cms: Uint8Array): string {
    const contentInfo = enfants(lire(cms));
    const enveloped = enfants(enfants(contentInfo[1])[0]);
    const premierRecipient = enfants(enveloped[1])[0];
    const issuerAndSerial = enfants(premierRecipient)[1];
    return lireEntierHex(enfants(issuerAndSerial)[1]);
  }

  it("chiffre vers le certificat que le sélecteur a retenu, et non un autre", async () => {
    const transport = new DirectCndaSmtpTransport(config(), () => Promise.resolve(selection()));
    const resultat = await transport.chiffrerPourEnvoi(FICHIER, ENVELOPPE);
    assert.ok(resultat, "le mode cms doit produire un flux chiffré");

    // La preuve est dans le DER, pas dans la trace que nous produisons
    // nous-mêmes : on relit le destinataire inscrit dans l'objet CMS.
    assert.equal(
      serieDuDestinataire(resultat!.flux.cmsDer),
      destinataire.serie,
      "le destinataire inscrit dans l'objet CMS doit être le certificat retenu",
    );
    assert.equal(resultat!.selection.serie, destinataire.serie);
    assert.equal(resultat!.flux.trace.certificatSerie, destinataire.serie);
  });

  it("demande le certificat de l'adresse que le fichier désigne", async () => {
    const demandees: string[] = [];
    const transport = new DirectCndaSmtpTransport(config(), (adresse) => {
      demandees.push(adresse);
      return Promise.resolve(selection());
    });
    await transport.chiffrerPourEnvoi(FICHIER, ENVELOPPE);
    assert.deepEqual(demandees, [BAL], "l'adresse vient de l'enveloppe, pas d'un réglage");
  });

  it("refuse quand le sélecteur n'a rien retenu, et reprend son motif", async () => {
    const transport = new DirectCndaSmtpTransport(config(), () =>
      Promise.resolve(selection({
        retenu: false,
        derBase64: null,
        motif: "Le certificat 7FC8 figure dans la liste de révocation du 2026-09-03.",
      })));
    await assert.rejects(
      () => transport.chiffrerPourEnvoi(FICHIER, ENVELOPPE),
      (e: unknown) => {
        assert.equal((e as { code: string }).code, "certificat_indisponible");
        assert.match((e as Error).message, /liste de révocation/);
        return true;
      },
    );
  });

  it("refuse quand aucun résolveur ne lui a été fourni", async () => {
    // Sans résolveur, il n'existe aucune autre voie : c'est tout l'objet.
    const transport = new DirectCndaSmtpTransport(config(), null);
    await assert.rejects(
      () => transport.chiffrerPourEnvoi(FICHIER, ENVELOPPE),
      (e: unknown) => {
        assert.equal((e as { code: string }).code, "resolveur_absent");
        return true;
      },
    );
  });

  it("ne demande aucun certificat quand le chiffrement n'est pas demandé", async () => {
    let appele = false;
    const transport = new DirectCndaSmtpTransport(config("aucun"), () => {
      appele = true;
      return Promise.resolve(selection());
    });
    const resultat = await transport.chiffrerPourEnvoi(FICHIER, ENVELOPPE);
    assert.equal(resultat, null);
    assert.equal(appele, false, "la piste non chiffrée du § 6.9.2 n'a pas de certificat à choisir");
  });
});
