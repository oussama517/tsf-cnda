// =============================================================================
// Les envois de campagne VALID-PTV-001 v1.06 — aperçu d'abord, envoi ensuite.
//
// POURQUOI CE TEST EXISTE
//
// La règle de la campagne tient en une phrase : aucun envoi réel ne part sans
// qu'on ait montré que tous les prérequis du test sont réunis. Ce test vérifie
// qu'elle est tenue PAR CONSTRUCTION :
//
//   * l'aperçu n'envoie rien, et ne rend un jeton que si tout est vert ;
//   * l'envoi refait l'aperçu, et refuse un jeton qui ne correspond plus ;
//   * la compression suit le test, pas la configuration ;
//   * le certificat révoqué imposé ne sert qu'au premier envoi de 6.9.1.2 et
//     6.9.1.4, et seulement si la liste installée le nomme ;
//   * chaque envoi laisse sa trace, même quand le journal ordinaire refuse.
//
// Le chiffrement à blanc est le vrai : les certificats sont ceux de deux PKI de
// laboratoire, l'une pour 01996, l'autre fabriquée ici pour 02997. Seul le
// dépôt SMTP est doublé — il ouvrirait une socket.
// =============================================================================

import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, before, describe, it } from "node:test";

import type { ConfigTransport } from "../config.ts";
import { depuisPem } from "../der.ts";
import { DirectCndaSmtpTransport } from "../smtp.ts";
import type { CertificatSelectionne, EnveloppeSmtp, FichierB2, RecuTransmission } from "../transport.ts";
import type { TestCampagne } from "../db.ts";
import {
  type BaseCampagne,
  type Controle,
  DemandeInvalide,
  type EnvoiConsigne,
  envoyerCampagne,
  type OptionsCampagne,
  preparerEnvoiCampagne,
} from "../campagne.ts";
import { empreinteSha256 } from "../annuaire.ts";

const PKI_01996 = process.env.TSF_TEST_PKI;
if (!PKI_01996) {
  throw new Error("TSF_TEST_PKI n'est pas défini : lancez ces tests par supabase/scripts/run_transport_tests.sh.");
}

// Une seconde PKI de laboratoire, pour la BAL que les tests 6.9.1.2 et 6.9.1.4 imposent.
const SCRIPT_PKI = join(dirname(fileURLToPath(import.meta.url)), "../../../scripts/make_test_pki.sh");
let PKI_02997 = "";
before(() => {
  PKI_02997 = mkdtempSync(join(tmpdir(), "tsf-pki-02997-"));
  execFileSync(SCRIPT_PKI, [PKI_02997], { env: { ...process.env, TSF_TEST_BAL: "02997@997.02.rss.fr" }, stdio: "ignore" });
});
after(() => rmSync(PKI_02997, { recursive: true, force: true }));

const lirePem = (pki: string, fichier: string, etiquette: string) =>
  depuisPem(readFileSync(join(pki, fichier), "utf8"), etiquette);
const b64 = (o: Uint8Array) => Buffer.from(o).toString("base64");

async function certificat(pki: string, nom: string, derogation?: string): Promise<CertificatSelectionne> {
  const der = lirePem(pki, `${nom}.crt`, "CERTIFICATE");
  return {
    certificateId: `${nom}-id`,
    derBase64: b64(der),
    autoritesBase64: [b64(lirePem(pki, "racine.crt", "CERTIFICATE")), b64(lirePem(pki, "intermediaire.crt", "CERTIFICATE"))],
    crlBase64: b64(lirePem(pki, "lcr.pem", "X509 CRL")),
    empreinte: await empreinteSha256(der),
    serie: nom,
    bal: "",
    sourceRevocation: "liste de laboratoire",
    retenu: true,
    motif: "",
    derogationRevocation: derogation,
  };
}

const CATALOGUE: Record<string, TestCampagne> = {
  ANNUAIRE_CERTIFICAT: { code: "ANNUAIRE_CERTIFICAT", paragraphe: "§ 5.5", intitule: "", nature: "annuaire", bal_imposee: null, compression: null, chiffrement: null, certificat_revoque: false, conditionnel: false },
  AUTRES_PS_1: { code: "AUTRES_PS_1", paragraphe: "§ 6.9.1.1", intitule: "non compressé", nature: "envoi", bal_imposee: null, compression: false, chiffrement: true, certificat_revoque: false, conditionnel: false },
  AUTRES_PS_2: { code: "AUTRES_PS_2", paragraphe: "§ 6.9.1.2", intitule: "révoqué", nature: "envoi", bal_imposee: "02997@997.02.rss.fr", compression: false, chiffrement: true, certificat_revoque: true, conditionnel: false },
  AUTRES_PS_3: { code: "AUTRES_PS_3", paragraphe: "§ 6.9.1.3", intitule: "compressé", nature: "envoi", bal_imposee: null, compression: true, chiffrement: true, certificat_revoque: false, conditionnel: false },
  AUTRES_PS_NC_1: { code: "AUTRES_PS_NC_1", paragraphe: "§ 6.9.2.1", intitule: "non chiffré", nature: "envoi", bal_imposee: null, compression: false, chiffrement: false, certificat_revoque: false, conditionnel: true },
  AUTRES_PS_NC_2: { code: "AUTRES_PS_NC_2", paragraphe: "§ 6.9.2.2", intitule: "compressé, non chiffré", nature: "envoi", bal_imposee: null, compression: true, chiffrement: false, certificat_revoque: false, conditionnel: true },
};

const DEROGATION = "VALID-PTV-001 v1.06 § 6.9.1.2 : chiffrement volontaire avec le certificat révoqué fourni par le GIE";

const CONFIG: ConfigTransport = {
  environnement: "GIE_VALIDATION",
  smtp: { host: "relais.exemple.invalid", port: 25, username: "u", password: "p", expediteur: "emetteur@exemple.invalid", chiffrement: "aucun" },
  pop3: { host: "releve.exemple.invalid", port: 110, username: "u", password: "p", chiffrement: "aucun", supprimerApresReleve: false },
  chiffrementContenu: { mode: "cms", sujetAttendu: { O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" }, compresser: false },
};

const LIGNE_000 = "000TP992521013" + " ".repeat(114);

interface Scenario {
  bal: string;
  controles?: Controle[];
  imposee?: () => Promise<CertificatSelectionne>;
  ordinaire?: () => Promise<CertificatSelectionne>;
  quatreMille?: boolean;
  journalRefuse?: boolean;
  sha256?: string;
}

function monter(s: Scenario) {
  const appels = {
    envois: [] as Array<{ config: ConfigTransport; fichier: FichierB2; enveloppe: EnveloppeSmtp }>,
    journal: [] as RecuTransmission[],
    consignes: [] as EnvoiConsigne[],
    resolutions: [] as string[],
  };
  const base: BaseCampagne = {
    testCampagne: (t) => Promise.resolve(CATALOGUE[t]),
    controlesCampagne: () =>
      Promise.resolve(s.controles ?? [
        { controle: "zone_message", categorie: "local", ok: true, detail: "TSF - HK INVEST" },
        { controle: "identifiant_chiffrement", categorie: "externe", ok: true, detail: "ID-LABO" },
      ]),
    fichierDuLot: (batchId) =>
      Promise.resolve({ batchId, filename: "GIE-001.b2", content: LIGNE_000 + "\n", sha256: s.sha256 ?? "a".repeat(64), fileId: "000001", recordCount: 1 }),
    enveloppeDuLot: () =>
      Promise.resolve({
        subject: `IR/2026/2026091410101${Math.floor(Math.random() * 10)}000001/00001`,
        compostage: "20260914101010000001",
        contentDescription: "IRISTEST/B2",
        recipientAddress: s.bal,
        isTest: true,
        encryptionSoftwareId: "ID-LABO",
      }),
    certificatPour: (a) => {
      appels.resolutions.push(`ordinaire:${a}`);
      return s.ordinaire!();
    },
    certificatImpose: (t, a) => {
      appels.resolutions.push(`impose:${t}:${a}`);
      return s.imposee!();
    },
    quatreMilleRecu: () => Promise.resolve(s.quatreMille === true),
    journaliserTentative: (_b, _t, recu) => {
      if (s.journalRefuse) return Promise.reject(new Error("record_transmission_attempt : encryption_id_unassigned"));
      appels.journal.push(recu);
      return Promise.resolve();
    },
    consignerEnvoiCampagne: (p) => {
      appels.consignes.push(p);
      return Promise.resolve(`run-${appels.consignes.length}`);
    },
    traceExecution: (id) => Promise.resolve({ run_id: id, statut_final: "émis — en attente" }),
  };
  const options = (config: ConfigTransport | Error = CONFIG): OptionsCampagne => ({
    config,
    transport: "smtp_cnda",
    // Le vrai transport, sauf le dépôt SMTP : il ouvrirait une socket.
    fabriquerTransport: (cfg, resolveur) => {
      const reel = new DirectCndaSmtpTransport(cfg, resolveur);
      return {
        chiffrerPourEnvoi: (f, e) => reel.chiffrerPourEnvoi(f, e),
        sendB2: async (f, e) => {
          appels.envois.push({ config: cfg, fichier: f, enveloppe: e });
          const r = await reel.chiffrerPourEnvoi(f, e);
          const derogation = r?.flux.trace.derogationRevocation ?? "";
          return {
            accepte: true,
            remoteMessageId: "250 2.0.0 Ok: queued as LABO",
            errorCode: "",
            errorMessage: "",
            // En clair, aucun certificat n'a servi.
            certificat: r === null ? undefined : {
              empreinte: r!.selection.empreinte,
              serie: r!.selection.serie,
              bal: e.recipientAddress,
              validation: derogation ? `conforme hors révocation — ${derogation}` : "conforme",
              sourceRevocation: r!.selection.sourceRevocation,
            },
          };
        },
      };
    },
  });
  return { base, appels, options };
}

const controle = (a: { controles: Controle[] }, nom: string) => a.controles.find((c) => c.controle === nom);

describe("L'aperçu", () => {
  it("n'envoie rien, et ne rend un jeton que quand tout est vert", async () => {
    const { base, appels, options } = monter({ bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") });
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_1" }, options());

    assert.equal(appels.envois.length, 0, "un aperçu n'envoie jamais");
    assert.equal(a.pret, true, JSON.stringify(a.controles.filter((c) => !c.ok)));
    assert.match(a.jeton ?? "", /^[0-9a-f]{64}$/);
    assert.equal(controle(a, "chiffrement_a_blanc")?.ok, true, "les six contrôles ont réellement tourné");
    assert.equal(a.envoi?.bal, "01996@996.01.rss.fr");
    assert.equal(a.envoi?.identifiantFichier, "000001");
    assert.equal(a.envoi?.compression, false);
    assert.equal(a.envoi?.descriptionContenu, "IRISTEST/B2");
    assert.ok(a.envoi?.entetes.includes("Content-Description: IRISTEST/B2"));
    assert.ok(a.envoi?.entetes.includes("X-SV_CHIFFREMENT: ID-LABO"));
    assert.ok(a.envoi?.entetes.some((l) => l.startsWith("Content-Type: application/pkcs7-mime")));
    assert.ok(!a.envoi?.entetes.some((l) => /^Subject:/.test(l)), "le sujet se tire neuf à l'envoi : il n'est pas montré");
    assert.deepEqual(appels.resolutions, ["ordinaire:01996@996.01.rss.fr"]);
  });

  it("une configuration incomplète est un prérequis manquant, nommé, et rien d'autre", async () => {
    const { base, options } = monter({ bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") });
    const a = await preparerEnvoiCampagne(
      base,
      { batchId: "b1", test: "AUTRES_PS_1" },
      options(new Error("La variable d'environnement SMTP_HOST n'est pas définie.")),
    );
    assert.equal(a.pret, false);
    assert.equal(a.jeton, null);
    assert.match(controle(a, "configuration_transport")!.detail, /SMTP_HOST/);
  });

  it("refuse un environnement autre que GIE_VALIDATION", async () => {
    const { base, options } = monter({ bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") });
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_1" }, options({ ...CONFIG, environnement: "CNDA_TEST" }));
    assert.equal(a.pret, false);
    assert.equal(controle(a, "environnement_gie_validation")?.ok, false);
  });

  it("un contrôle rouge de la base suffit à retenir le jeton", async () => {
    const { base, options } = monter({
      bal: "01996@996.01.rss.fr",
      ordinaire: () => certificat(PKI_01996!, "destinataire"),
      controles: [{ controle: "identifiant_chiffrement", categorie: "externe", ok: false, detail: "non attribué" }],
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_1" }, options());
    assert.equal(a.pret, false);
    assert.equal(a.jeton, null);
  });

  it("la compression suit le test 6.9.1.3, pas la configuration", async () => {
    const { base, options } = monter({ bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") });
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_3" }, options());
    assert.equal(CONFIG.chiffrementContenu.compresser, false, "la configuration dit « non »");
    assert.equal(a.envoi?.compression, true);
    assert.equal(a.envoi?.descriptionContenu, "IRISTEST/B2/Z");
    assert.ok(a.envoi?.entetes.includes("Content-Description: IRISTEST/B2/Z"));
  });

  it("refuse une demande mal formée avant de toucher à quoi que ce soit", async () => {
    const { base, options } = monter({ bal: "02997@997.02.rss.fr" });
    await assert.rejects(preparerEnvoiCampagne(base, { batchId: "b1", test: "ANNUAIRE_CERTIFICAT" }, options()), DemandeInvalide);
    await assert.rejects(preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_2" }, options()), /phase/);
    await assert.rejects(preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_1", phase: "revoque" }, options()), DemandeInvalide);
  });
});

describe("§ 6.9.2 — les flux non chiffrés", () => {
  it("6.9.2.1 : prêt sans certificat, l'entité MIME de l'annexe A3-1 en clair", async () => {
    const { base, appels, options } = monter({ bal: "02997@997.02.rss.fr" });
    const a = await preparerEnvoiCampagne(base, { batchId: "b8", test: "AUTRES_PS_NC_1" }, options());

    assert.equal(a.pret, true, JSON.stringify(a.controles.filter((c) => !c.ok)));
    assert.match(a.jeton ?? "", /^[0-9a-f]{64}$/);
    assert.deepEqual(appels.resolutions, [], "aucun certificat n'est cherché");
    assert.equal(controle(a, "chiffrement_a_blanc"), undefined);
    assert.equal(controle(a, "flux_en_clair")?.ok, true);
    assert.equal(controle(a, "mode_chiffrement")?.ok, true, "le transport, lui, reste en « cms »");
    assert.equal(a.envoi?.chiffrement, false);
    assert.equal(a.envoi?.compression, false);
    assert.equal(a.envoi?.certificat, null);
    assert.equal(a.envoi?.descriptionContenu, "IRISTEST/B2");
    assert.ok(a.envoi?.entetes.includes("Content-Type: Application/EDI-consent"));
    assert.ok(a.envoi?.entetes.includes("Content-Transfer-Encoding: BASE64"));
    assert.ok(a.envoi?.entetes.includes("Content-Description: IRISTEST/B2"));
    assert.ok(a.envoi?.entetes.includes("X-SV_CHIFFREMENT: ID-LABO"));
    assert.ok(!a.envoi?.entetes.some((l) => /pkcs7|multipart|Content-Disposition/i.test(l)));
  });

  it("6.9.2.2 : compressé en clair, annoncé « /Z », consigné compressé et non chiffré", async () => {
    const { base, appels, options } = monter({ bal: "02997@997.02.rss.fr" });
    const a = await preparerEnvoiCampagne(base, { batchId: "b9", test: "AUTRES_PS_NC_2" }, options());
    assert.equal(a.pret, true, JSON.stringify(a.controles.filter((c) => !c.ok)));
    assert.equal(a.envoi?.compression, true);
    assert.equal(a.envoi?.descriptionContenu, "IRISTEST/B2/Z");
    assert.ok(a.envoi?.entetes.includes("Content-Description: IRISTEST/B2/Z"));

    const r = await envoyerCampagne(base, { batchId: "b9", test: "AUTRES_PS_NC_2", jeton: a.jeton! }, options());
    assert.equal(r.envoye, true);
    assert.equal(appels.envois[0].config.chiffrementContenu.mode, "aucun", "la copie de configuration part en clair");
    assert.equal(appels.envois[0].config.chiffrementContenu.compresser, true);
    assert.equal(CONFIG.chiffrementContenu.mode, "cms", "la configuration du transport n'a pas bougé");
    const c = appels.consignes[0];
    assert.equal(c.chiffrement, false);
    assert.equal(c.compression, true);
    assert.equal(c.descriptionContenu, "IRISTEST/B2/Z");
    assert.equal(c.empreinte, "");
    assert.equal(c.serie, "");
  });

  it("hors GIE_VALIDATION, un flux en clair n'est jamais prêt", async () => {
    const { base, options } = monter({ bal: "02997@997.02.rss.fr" });
    const a = await preparerEnvoiCampagne(base, { batchId: "b8", test: "AUTRES_PS_NC_1" }, options({ ...CONFIG, environnement: "PRODUCTION" }));
    assert.equal(a.pret, false);
    assert.equal(a.jeton, null);
    assert.equal(controle(a, "flux_en_clair")?.ok, false);
  });

  it("un transport configuré en clair bloque aussi ces tests : il ne doit jamais le rester", async () => {
    const { base, options } = monter({ bal: "02997@997.02.rss.fr" });
    const enClair = { ...CONFIG, chiffrementContenu: { ...CONFIG.chiffrementContenu, mode: "aucun" as const } };
    const a = await preparerEnvoiCampagne(base, { batchId: "b8", test: "AUTRES_PS_NC_1" }, options(enClair));
    assert.equal(a.pret, false);
    assert.equal(controle(a, "mode_chiffrement")?.ok, false);
  });

  it("le contrôle de la base « test demandé » reste souverain", async () => {
    const { base, options } = monter({
      bal: "02997@997.02.rss.fr",
      controles: [{ controle: "test_demande", categorie: "externe", ok: false, detail: "non demandé" }],
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b8", test: "AUTRES_PS_NC_1" }, options());
    assert.equal(a.pret, false);
    assert.equal(a.jeton, null);
  });
});

describe("L'envoi", () => {
  it("refuse sans le jeton de l'aperçu", async () => {
    const { base, appels, options } = monter({ bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") });
    const r = await envoyerCampagne(base, { batchId: "b1", test: "AUTRES_PS_1", jeton: "" }, options());
    assert.equal(r.envoye, false);
    assert.equal(r.refus, "jeton");
    assert.equal(appels.envois.length, 0);
    assert.equal(appels.consignes.length, 0);
  });

  it("refuse un jeton devenu faux — le fichier a changé depuis l'aperçu", async () => {
    const s: Scenario = { bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") };
    const { base, appels, options } = monter(s);
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_1" }, options());
    s.sha256 = "b".repeat(64);
    const r = await envoyerCampagne(base, { batchId: "b1", test: "AUTRES_PS_1", jeton: a.jeton! }, options());
    assert.equal(r.refus, "jeton");
    assert.equal(appels.envois.length, 0);
  });

  it("avec le jeton, envoie une fois, journalise, et consigne toute la trace", async () => {
    const { base, appels, options } = monter({ bal: "01996@996.01.rss.fr", ordinaire: () => certificat(PKI_01996!, "destinataire") });
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_3" }, options());
    const r = await envoyerCampagne(base, { batchId: "b1", test: "AUTRES_PS_3", jeton: a.jeton! }, options());

    assert.equal(r.envoye, true);
    assert.equal(appels.envois.length, 1);
    assert.equal(appels.envois[0].config.chiffrementContenu.compresser, true, "la copie de configuration porte la compression du test");
    assert.equal(appels.journal.length, 1, "le journal ordinaire reçoit la tentative");
    const c = appels.consignes[0];
    assert.equal(c.test, "AUTRES_PS_3");
    assert.equal(c.jeton, a.jeton);
    assert.equal(c.bal, "01996@996.01.rss.fr");
    assert.equal(c.identifiantFichier, "000001");
    assert.equal(c.compression, true);
    assert.equal(c.chiffrement, true);
    assert.equal(c.descriptionContenu, "IRISTEST/B2/Z");
    assert.equal(c.identifiantLogiciel, "ID-LABO");
    assert.equal(c.empreinte, a.envoi?.certificat?.empreinte);
    assert.equal(c.derogation, "");
    assert.equal(c.smtpAccepte, true);
    assert.equal(r.trace?.run_id, "run-1");
  });

  it("consigne la trace même quand le journal ordinaire refuse", async () => {
    const { base, appels, options } = monter({
      bal: "01996@996.01.rss.fr",
      ordinaire: () => certificat(PKI_01996!, "destinataire"),
      journalRefuse: true,
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b1", test: "AUTRES_PS_1" }, options());
    const r = await envoyerCampagne(base, { batchId: "b1", test: "AUTRES_PS_1", jeton: a.jeton! }, options());
    assert.equal(r.envoye, true);
    assert.match(r.journal, /^NON consigné : .*encryption_id_unassigned/);
    assert.equal(appels.consignes.length, 1);
  });
});

describe("§ 6.9.1.2 — le certificat révoqué imposé, puis le renvoi", () => {
  it("premier envoi : chiffre avec le certificat imposé, que la liste nomme, et le dit", async () => {
    const { base, appels, options } = monter({
      bal: "02997@997.02.rss.fr",
      imposee: () => certificat(PKI_02997, "revoque", DEROGATION),
      controles: [
        { controle: "certificat_revoque_impose", categorie: "externe", ok: true, detail: "" },
        { controle: "certificat_de_renvoi", categorie: "externe", ok: false, detail: "pas encore téléchargé" },
      ],
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b2", test: "AUTRES_PS_2", phase: "revoque" }, options());

    assert.equal(a.pret, true, JSON.stringify(a.controles.filter((c) => !c.ok)));
    assert.ok(!a.controles.some((c) => c.controle === "certificat_de_renvoi"), "le renvoi n'est pas exigé au premier envoi");
    assert.deepEqual(appels.resolutions, ["impose:AUTRES_PS_2:02997@997.02.rss.fr"]);
    assert.equal(controle(a, "revocation_constatee")?.ok, true);
    assert.equal(a.envoi?.certificat?.derogation, DEROGATION);

    const r = await envoyerCampagne(base, { batchId: "b2", test: "AUTRES_PS_2", phase: "revoque", jeton: a.jeton! }, options());
    assert.equal(r.envoye, true);
    assert.equal(appels.consignes[0].derogation, DEROGATION, "la trace dit qu'un certificat révoqué a servi, et pourquoi");
  });

  it("premier envoi : le certificat imposé périmé, que la liste ne nomme plus, sert aussi, et le dit", async () => {
    // Le cas réel du 15/09/2026 : le « révoqué » remis par le GIE était périmé
    // depuis le 30/01/2026, et son AC l'avait retiré de sa liste.
    const { base, appels, options } = monter({
      bal: "02997@997.02.rss.fr",
      imposee: () => certificat(PKI_02997, "perime", DEROGATION),
      controles: [
        { controle: "certificat_revoque_impose", categorie: "externe", ok: true, detail: "" },
        { controle: "certificat_de_renvoi", categorie: "externe", ok: false, detail: "pas encore téléchargé" },
      ],
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b2", test: "AUTRES_PS_2", phase: "revoque" }, options());

    assert.equal(a.pret, true, JSON.stringify(a.controles.filter((c) => !c.ok)));
    assert.equal(controle(a, "revocation_constatee")?.ok, true);
    assert.match(controle(a, "revocation_constatee")!.detail, /hors d'usage : .*périmé le 2020-01-01/);
    assert.match(a.envoi?.certificat?.derogation ?? "", /périmé le 2020-01-01, donc retiré de la liste de révocation$/);

    const r = await envoyerCampagne(base, { batchId: "b2", test: "AUTRES_PS_2", phase: "revoque", jeton: a.jeton! }, options());
    assert.equal(r.envoye, true);
    assert.match(appels.consignes[0].derogation, /périmé le 2020-01-01/);
  });

  it("un certificat imposé que la liste ne nomme pas n'est pas un certificat révoqué : pas de jeton", async () => {
    const { base, options } = monter({
      bal: "02997@997.02.rss.fr",
      imposee: () => certificat(PKI_02997, "destinataire", DEROGATION),
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b2", test: "AUTRES_PS_2", phase: "revoque" }, options());
    assert.equal(a.pret, false);
    assert.equal(controle(a, "revocation_constatee")?.ok, false);
  });

  it("sans dérogation, le certificat révoqué reste refusé — le sélecteur ordinaire ne passe jamais outre", async () => {
    const { base, options } = monter({
      bal: "02997@997.02.rss.fr",
      imposee: () => certificat(PKI_02997, "revoque"),
    });
    const a = await preparerEnvoiCampagne(base, { batchId: "b2", test: "AUTRES_PS_2", phase: "revoque" }, options());
    assert.equal(a.pret, false);
    assert.match(controle(a, "chiffrement_a_blanc")!.detail, /révocation/);
  });

  it("le renvoi attend le 4000, puis repart avec le certificat valide, sans dérogation", async () => {
    const s: Scenario = {
      bal: "02997@997.02.rss.fr",
      ordinaire: () => certificat(PKI_02997, "destinataire"),
      controles: [
        { controle: "certificat_revoque_impose", categorie: "externe", ok: false, detail: "déjà servi" },
        { controle: "certificat_de_renvoi", categorie: "externe", ok: true, detail: "" },
      ],
    };
    const { base, appels, options } = monter(s);

    const avant = await preparerEnvoiCampagne(base, { batchId: "b3", test: "AUTRES_PS_2", phase: "renvoi" }, options());
    assert.equal(avant.pret, false);
    assert.equal(controle(avant, "quatre_mille_recu")?.ok, false);

    s.quatreMille = true;
    const a = await preparerEnvoiCampagne(base, { batchId: "b3", test: "AUTRES_PS_2", phase: "renvoi" }, options());
    assert.equal(a.pret, true, JSON.stringify(a.controles.filter((c) => !c.ok)));
    assert.ok(!a.controles.some((c) => c.controle === "certificat_revoque_impose"));
    assert.equal(a.envoi?.certificat?.derogation, "");
    assert.ok(appels.resolutions.every((r) => r.startsWith("ordinaire:")), "le renvoi n'emprunte jamais le certificat imposé");
  });
});
