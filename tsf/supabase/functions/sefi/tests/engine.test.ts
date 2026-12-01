// =============================================================================
// FacturationEngine : deux voies, et la preuve qu'elles ne se touchent pas.
//
// Le test qui compte n'est pas « la voie B2 est disponible » — c'est « rien de
// ce qu'on fait à la voie SEFi ne change la réponse de la voie B2 ». On le
// vérifie en faisant varier TOUT le contexte SEFi et en constatant que l'état
// du B2 est identique, octet pour octet.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { AssertionIndisponible, SefiRefus, exigerSpecialiteCompatible, specialiteCompatible } from "../assertion.ts";
import type { Assertions, FournisseurAssertion } from "../assertion.ts";
import { B2Provider, FacturationEngine, SefiProvider } from "../engine.ts";
import type { ContexteAppel } from "../engine.ts";
import { lireDocument, trouver, valeur } from "../xml.ts";
import { FEL, FEL_PROPOSEE } from "./fixtures.ts";

class AssertionDeLabo implements FournisseurAssertion {
  readonly demandes: string[] = [];
  obtenir(demande: { identifiantFacturation: string }): Promise<Assertions> {
    this.demandes.push(demande.identifiantFacturation);
    return Promise.resolve({
      assertionPs: "<saml:Assertion xmlns:saml='urn:labo'>PS</saml:Assertion>",
      assertionLps: "<saml:Assertion xmlns:saml='urn:labo'>LPS</saml:Assertion>",
    });
  }
}

function contexte(surcharge: Partial<ContexteAppel> = {}): ContexteAppel {
  return {
    companyId: "11111111-1111-1111-1111-111111111111",
    sefiActif: false,
    urlSefi: "",
    contexteLps: { id: "LPS-1", temps: "2026-09-03T10:00:00", version: "1.0" },
    contexteBam: {
      id: "BAM-1",
      temps: "2026-09-03T10:00:00",
      version: "1.0",
      couverture: {
        grandRegime: "01",
        organisme: "348",
        codeCentre: "9881",
        assure: { nir: "179026322041", cle: "703" },
        beneficiaire: { dateNaissance: "1979-02-01", rang: 1 },
      },
    },
    ...surcharge,
  };
}

function moteur(assertions: FournisseurAssertion = new AssertionIndisponible()) {
  return new FacturationEngine(new B2Provider(), new SefiProvider(assertions));
}

describe("La voie B2 est imperméable à SEFi", () => {
  const m = moteur();

  it("reste disponible que SEFi soit activé ou non", () => {
    const eteint = m.voies(contexte({ sefiActif: false }))[0];
    const allume = m.voies(contexte({ sefiActif: true }))[0];
    assert.deepEqual(eteint, allume);
    assert.equal(eteint.disponible, true);
  });

  it("rend le même état quel que soit le contexte SEFi", () => {
    // On fait varier tout ce qui peut l'être côté SEFi ; l'état B2 ne bouge pas.
    const etats = [
      contexte({ sefiActif: true, urlSefi: "https://exemple.invalid/lps" }),
      contexte({ sefiActif: false, urlSefi: "" }),
      contexte({ sefiActif: true, urlSefi: "" }),
    ].map((c) => JSON.stringify(m.voies(c)[0]));
    assert.equal(new Set(etats).size, 1, "l'état de la voie B2 a varié");
  });

  it("ne lit aucun argument pour décider", () => {
    // `disponible()` du B2 n'a pas de paramètre : il ne PEUT pas dépendre de
    // l'état SEFi. C'est la garantie structurelle, pas seulement observée.
    assert.equal(m.b2.disponible.length, 0);
    assert.equal(m.b2.disponible(), true);
  });

  it("reste la voie par défaut même quand SEFi est activé", () => {
    assert.equal(m.defaut(), "b2");
  });

  it("se choisit sans condition", () => {
    assert.equal(m.choisir("b2", contexte({ sefiActif: false })).nom, "b2");
  });
});

describe("Le plan B2 désigne la chaîne existante, il ne la refait pas", () => {
  it("nomme la fonction SQL et la fonction Edge du B2", () => {
    const plan = new B2Provider().preparer();
    assert.equal(plan.voie, "b2");
    if (plan.voie !== "b2") return;
    assert.equal(plan.rpc, "build_b2_file_grouped");
    assert.equal(plan.fonctionEdge, "teletransmission");
  });
});

describe("La voie SEFi", () => {
  it("est fermée par défaut", () => {
    const m = moteur();
    assert.equal(m.voies(contexte())[1].disponible, false);
    assert.throws(() => m.choisir("sefi", contexte()), (e: unknown) => {
      assert.equal((e as SefiRefus).code, "sefi_desactive");
      return true;
    });
  });

  it("s'ouvre quand le drapeau est levé", () => {
    const m = moteur();
    assert.equal(m.voies(contexte({ sefiActif: true }))[1].disponible, true);
    assert.equal(m.choisir("sefi", contexte({ sefiActif: true })).nom, "sefi");
  });

  it("refuse de préparer quoi que ce soit tant que le drapeau est baissé", async () => {
    const m = moteur(new AssertionDeLabo());
    await assert.rejects(
      () => m.sefi.preparer(contexte({ sefiActif: false, urlSefi: "https://x.invalid" }), "controlerRecevabilite", FEL_PROPOSEE, "m-1"),
      (e: unknown) => (e as SefiRefus).code === "sefi_desactive",
    );
  });

  it("refuse quand aucune adresse ne lui a été fournie", async () => {
    // Jamais de valeur en dur : l'adresse vient de `sefi_endpoints`.
    const m = moteur(new AssertionDeLabo());
    await assert.rejects(
      () => m.sefi.preparer(contexte({ sefiActif: true }), "controlerRecevabilite", FEL_PROPOSEE, "m-1"),
      (e: unknown) => (e as SefiRefus).code === "url_absente",
    );
  });

  it("refuse quand aucun fournisseur d'assertion n'est raccordé", async () => {
    const m = moteur();
    await assert.rejects(
      () =>
        m.sefi.preparer(
          contexte({ sefiActif: true, urlSefi: "https://exemple.invalid/lps" }),
          "controlerRecevabilite",
          FEL_PROPOSEE,
          "m-1",
        ),
      (e: unknown) => {
        assert.equal((e as SefiRefus).code, "assertion_indisponible");
        assert.match((e as Error).message, /CPx/);
        return true;
      },
    );
  });
});

describe("L'enveloppe préparée", () => {
  it("porte les quatre en-têtes du WSDL, dans l'ordre", async () => {
    const assertions = new AssertionDeLabo();
    const m = moteur(assertions);
    const plan = await m.sefi.preparer(
      contexte({ sefiActif: true, urlSefi: "https://exemple.invalid/lps" }),
      "controlerRecevabilite",
      FEL_PROPOSEE,
      "urn:uuid:message-1",
    );
    assert.equal(plan.voie, "sefi");
    if (plan.voie !== "sefi") return;

    const entete = trouver(lireDocument(plan.corps), "Header");
    assert.deepEqual(entete!.enfants.map((e) => e.local), [
      "Security",
      "ContexteLPS",
      "ContexteBAM",
      "MessageID",
    ]);
  });

  it("annonce l'action SOAP 1.2 dans le type de contenu, pas en en-tête HTTP", () => {
    // C'est la différence SOAP 1.1 / 1.2 qui casse le plus souvent un premier
    // appel : en 1.2 l'action est un paramètre du Content-Type.
    const m = moteur(new AssertionDeLabo());
    return m.sefi
      .preparer(
        contexte({ sefiActif: true, urlSefi: "https://exemple.invalid/lps" }),
        "valider",
        FEL,
        "urn:uuid:message-2",
      )
      .then((plan) => {
        assert.equal(plan.voie, "sefi");
        if (plan.voie !== "sefi") return;
        assert.equal(
          plan.typeDeContenu,
          'application/soap+xml; charset=utf-8; action="urn:ServiceAccueilSEFiTransport:2.0.0:valider"',
        );
      });
  });

  it("demande l'assertion au nom du PS FACTURANT, pas de l'émetteur", async () => {
    // SEL-MP-015 § 3.2, utilisation en multi-sociétés : l'identifiant de
    // facturation de l'assertion PS doit être celui de la société MANDANTE.
    const assertions = new AssertionDeLabo();
    const m = moteur(assertions);
    await m.sefi.preparer(
      contexte({ sefiActif: true, urlSefi: "https://exemple.invalid/lps" }),
      "controlerRecevabilite",
      FEL_PROPOSEE,
      "urn:uuid:message-3",
    );
    assert.deepEqual(assertions.demandes, [FEL.psFacturant.numero]);
  });

  it("porte le contexte BAM que SEL-MP-015 § 3.2 énumère", async () => {
    const m = moteur(new AssertionDeLabo());
    const plan = await m.sefi.preparer(
      contexte({ sefiActif: true, urlSefi: "https://exemple.invalid/lps" }),
      "controlerRecevabilite",
      FEL_PROPOSEE,
      "urn:uuid:message-4",
    );
    if (plan.voie !== "sefi") return assert.fail("plan SEFi attendu");
    const bam = trouver(lireDocument(plan.corps), "ContexteBAM");
    assert.equal(valeur(bam!, "COUVERTURE/GrandRegime"), "01");
    assert.equal(valeur(bam!, "COUVERTURE/Organisme"), "348");
    assert.equal(valeur(bam!, "COUVERTURE/CodeCentre"), "9881");
    assert.equal(valeur(bam!, "COUVERTURE/ASSURE/Id/Num"), "179026322041");
    assert.equal(valeur(bam!, "COUVERTURE/BENEFICIAIRE/Rang"), "1");
    assert.equal(bam!.attributs.Version, "1.0");
  });
});

describe("Compatibilité spécialité / autorisation LPS", () => {
  it("interdit la spécialité 55 à un LPS « TX uniquement »", () => {
    // FACT-SFG-030 § 2.3, tableau : la case 55 × « TX uniquement » vaut INTERDIT.
    assert.equal(specialiteCompatible("55", "TX"), false);
    assert.equal(specialiteCompatible("56", "TX"), true);
    assert.equal(specialiteCompatible("55", "TS_ET_TX"), true);
    assert.equal(specialiteCompatible("56", "TS_ET_TX"), true);
  });

  it("refuse nommément plutôt que de laisser passer", () => {
    assert.throws(() => exigerSpecialiteCompatible("55", "TX"), (e: unknown) => {
      assert.equal((e as SefiRefus).code, "specialite_incompatible");
      return true;
    });
  });
});
