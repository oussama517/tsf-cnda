// =============================================================================
// L'appel complet, avec un transport injecté.
//
// Aucun réseau : le transport est une fonction qu'on fournit. C'est ce qui rend
// la chaîne éprouvable hors ligne, exactement comme le chiffrement du B2.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { calculer } from "../client.ts";
import type { Transport } from "../client.ts";
import { SessionPec } from "../identifiants.ts";
import { PecRefus } from "../types.ts";
import { lireDocument, trouver, valeur } from "../xml.ts";
import {
  DEMANDE, FAUT_DROITS, FAUT_METIER, REPONSE_DEUX_COUVERTURES, contexte,
} from "./fixtures.ts";

const IDS = { login: "992512345", motDePasse: "un-mot-de-passe-de-test" };
const REGLAGES = {
  url: "https://exemple.invalid/lps",
  numeroAutorisation: "AUTORISATION-DE-TEST",
  delaiMs: 30_000,
};

function transportQuiRend(corps: string, capture?: { envoye?: string; url?: string; entetes?: Record<string, string> }): Transport {
  return (url, init) => {
    if (capture) {
      capture.envoye = init.body;
      capture.url = url;
      capture.entetes = init.headers;
    }
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(corps) });
  };
}

describe("Refus avant tout appel", () => {
  it("refuse sans adresse", async () => {
    const s = new SessionPec(IDS);
    await assert.rejects(
      () => calculer(s, { ...REGLAGES, url: "" }, contexte(), DEMANDE, "m-1", transportQuiRend("")),
      (e: unknown) => (e as PecRefus).code === "url_absente",
    );
  });

  it("refuse sans numéro d'autorisation CNDA", async () => {
    const s = new SessionPec(IDS);
    await assert.rejects(
      () => calculer(s, { ...REGLAGES, numeroAutorisation: "" }, contexte(), DEMANDE, "m-1", transportQuiRend("")),
      (e: unknown) => (e as PecRefus).code === "numero_autorisation_absent",
    );
  });

  it("refuse quand un troisième essai bloquerait le compte", async () => {
    const s = new SessionPec(IDS);
    s.enregistrerReponse({ positive: false, authentification: true });
    s.enregistrerReponse({ positive: false, authentification: true });
    await assert.rejects(
      () => calculer(s, REGLAGES, contexte(), DEMANDE, "m-1", transportQuiRend("")),
      (e: unknown) => (e as PecRefus).code === "blocage_imminent",
    );
  });
});

describe("L'enveloppe émise", () => {
  it("porte les cinq en-têtes dans l'ordre des exemples officiels", async () => {
    const capture: { envoye?: string } = {};
    await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES, capture),
    );
    const entete = trouver(lireDocument(capture.envoye!), "Header");
    assert.deepEqual(entete!.enfants.map((e) => e.local), [
      "ContexteBAM", "MessageID", "Action", "ContexteLPS", "Security",
    ]);
  });

  it("annonce l'action dans le type de contenu, comme SOAP 1.2 l'impose", async () => {
    const capture: { entetes?: Record<string, string> } = {};
    await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES, capture),
    );
    assert.equal(
      capture.entetes!["content-type"],
      'application/soap+xml; charset=utf-8; action="urn:servicepecb2:4.0.1:calculer"',
    );
  });

  it("porte le login Espace pro comme émetteur des DEUX contextes", async () => {
    // « Dans les contextes LPS et BAM, le n° d'émetteur doit être renseigné
    // uniquement avec l'identifiant (ou login) utilisé par le Transporteur pour
    // se connecter à Espace pro. »
    const capture: { envoye?: string } = {};
    await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES, capture),
    );
    const doc = lireDocument(capture.envoye!);
    assert.equal(valeur(trouver(doc, "ContexteBAM")!, "Emetteur"), IDS.login);
    assert.equal(valeur(trouver(doc, "ContexteLPS")!, "Emetteur"), IDS.login);
  });

  it("recopie la date de réalisation dans DateRef du contexte BAM", async () => {
    // « Attention : cet élément doit être identique à DE_PEC_006. »
    const capture: { envoye?: string } = {};
    await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES, capture),
    );
    const bam = trouver(lireDocument(capture.envoye!), "ContexteBAM")!;
    assert.equal(valeur(bam, "DateRef"), DEMANDE.dateRealisation);
    assert.equal(valeur(bam, "COUVERTURE/ASSURE/Id/Num"), DEMANDE.nirAssure);
    assert.equal(valeur(bam, "COUVERTURE/BENEFICIAIRE/DateNai"), DEMANDE.dateNaissance);
    assert.equal(valeur(bam, "COUVERTURE/BENEFICIAIRE/Rang"), String(DEMANDE.rangNaissance));
  });

  it("porte le numéro d'autorisation dans IDAM, avec R=4", async () => {
    const capture: { envoye?: string } = {};
    await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES, capture),
    );
    const idam = trouver(lireDocument(capture.envoye!), "IDAM")!;
    assert.equal(idam.attributs.R, "4");
    assert.equal(idam.texte, REGLAGES.numeroAutorisation);
  });
});

describe("Le mot de passe", () => {
  it("part bien dans l'enveloppe émise", async () => {
    const capture: { envoye?: string } = {};
    await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES, capture),
    );
    assert.ok(capture.envoye!.includes(IDS.motDePasse));
  });

  it("est masqué dans ce qui sera journalisé", async () => {
    // La requête brute est conservée ; le mot de passe n'a rien à y faire.
    const r = await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES),
    );
    assert.ok(!r.requeteJournalisable.includes(IDS.motDePasse));
    assert.match(r.requeteJournalisable, /<wsse:Password>\*+<\/wsse:Password>/);
    // Le reste de l'enveloppe est intact.
    assert.ok(r.requeteJournalisable.includes(IDS.login));
  });
});

describe("Les réponses", () => {
  it("met la réponse à plat quand elle aboutit", async () => {
    const r = await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(REPONSE_DEUX_COUVERTURES),
    );
    assert.equal(r.erreur, null);
    assert.equal(r.donnees?.situation, "CMU-C");
    assert.equal(r.donnees?.taux, 65);
    assert.ok(r.recueA);
  });

  it("rend l'erreur métier sans lever d'exception", async () => {
    const r = await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1",
      transportQuiRend(FAUT_METIER),
    );
    assert.equal(r.donnees, null);
    assert.equal(r.erreur?.code, "pec_ps_15");
    assert.equal(r.erreur?.famille, "metier");
  });

  it("compte un refus de droits dans les essais, pas une erreur métier", async () => {
    const metier = new SessionPec(IDS);
    await calculer(metier, REGLAGES, contexte(), DEMANDE, "m-1", transportQuiRend(FAUT_METIER));
    assert.equal(metier.echecsConsecutifs, 0);

    const droits = new SessionPec(IDS);
    await calculer(droits, REGLAGES, contexte(), DEMANDE, "m-2", transportQuiRend(FAUT_DROITS));
    assert.equal(droits.echecsConsecutifs, 1);
  });

  it("traite une panne de transport en erreur SSL 990", async () => {
    const transport: Transport = () => Promise.reject(new Error("handshake failure"));
    const r = await calculer(
      new SessionPec(IDS), REGLAGES, contexte(), DEMANDE, "m-1", transport,
    );
    assert.equal(r.erreur?.code, "990");
    assert.equal(r.erreur?.famille, "ssl");
    assert.equal(r.reponseBrute, null);
  });

  it("autorise la conservation du couple après la première réponse positive", async () => {
    const s = new SessionPec(IDS);
    assert.equal(s.conservable(), false);
    await calculer(s, REGLAGES, contexte(), DEMANDE, "m-1", transportQuiRend(REPONSE_DEUX_COUVERTURES));
    assert.equal(s.conservable(), true);
  });
});
