// =============================================================================
// La couche SCOR.
//
// Ce que ce fichier vérifie surtout, c'est la LIMITE : ce qui est spécifié est
// appliqué, ce qui ne l'est pas refuse nommément. Un module qui rendrait un
// SCANORDO plausible serait pire qu'un module qui refuse.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import { SefiRefus } from "../assertion.ts";
import {
  NATURES_PJ,
  construireEnteteSeh,
  construireMessageScor,
  construireScanordo,
  diffuserVersOct,
  graverCdrom,
  horodatageLot,
  identifiantReutilisable,
  natureAdmise,
  typeLotScor,
} from "../scor.ts";

describe("Les natures de pièce justificative", () => {
  it("porte les onze natures de FACT-SFG-033 § 2.3", () => {
    assert.equal(Object.keys(NATURES_PJ).length, 11);
    for (const code of ["PRST", "DAPA", "ANST", "ASF", "FSNC", "XFAM", "XAAM", "XFAN", "XAAN", "FRST", "AUTP"]) {
      assert.ok(code in NATURES_PJ, `${code} manque`);
    }
  });

  it("réserve la facture papier S3601 au flux B2", () => {
    // Le tableau du § 2.3 ne coche FSNC que dans la colonne « facture IRIS/B2 » :
    // une FEL EST la facture, elle n'a pas de facture papier à joindre.
    assert.equal(natureAdmise("FSNC", "b2"), true);
    assert.equal(natureAdmise("FSNC", "fel"), false);
  });

  it("admet les quatre formes du 606b dans les deux voies", () => {
    for (const nature of ["XFAM", "XAAM", "XFAN", "XAAN"] as const) {
      assert.equal(natureAdmise(nature, "fel"), true);
      assert.equal(natureAdmise(nature, "b2"), true);
    }
  });
});

describe("Le lot SCOR", () => {
  it("distingue un lot de FEL d'un lot B2", () => {
    // FACT-SFG-033 § 2.4.1.3 : « si les pièces justificatives sont liées à des
    // factures réalisées en ligne (FEL) ce champ est renseigné avec la valeur
    // "1". Sinon ce champ prend la valeur "2" ».
    assert.equal(typeLotScor("fel"), "1");
    assert.equal(typeLotScor("b2"), "2");
  });

  it("horodate à minuit, littéralement", () => {
    // « Le progiciel doit renseigner ce champ suivant le format suivant :
    // AAAA-MM-JJT00:00:00 ». L'heure est à zéro, ce n'est pas un gabarit.
    assert.equal(horodatageLot("2026-09-03"), "2026-09-03T00:00:00");
  });

  it("refuse une date illisible plutôt que d'en fabriquer une", () => {
    assert.throws(() => horodatageLot("03/09/2026"), /illisible/);
  });
});

describe("La réutilisation d'un identifiant de PJ", () => {
  it("l'autorise seulement après une FEL acquittée", () => {
    assert.equal(
      identifiantReutilisable({
        transmisPourFel: true,
        accuseReceptionRecu: true,
        arlPositifSurDossierInitial: true,
      }),
      true,
    );
  });

  it("la refuse pour une PJ qui n'a servi qu'à une facture B2", () => {
    // « Une facture électronique au format B2 ne reçoit pas d'accusé de
    // réception de la part de l'AMO […] cet identifiant ne peut être transmis.
    // La PJ numérique devra à nouveau être créée. »
    assert.equal(
      identifiantReutilisable({
        transmisPourFel: false,
        accuseReceptionRecu: false,
        arlPositifSurDossierInitial: true,
      }),
      false,
    );
  });

  it("la refuse sans ARL positif sur le dossier initial", () => {
    assert.equal(
      identifiantReutilisable({
        transmisPourFel: true,
        accuseReceptionRecu: true,
        arlPositifSurDossierInitial: false,
      }),
      false,
    );
  });
});

describe("Ce que le package ne permet pas d'écrire", () => {
  const refuse = (f: () => never, code: string, motif: RegExp) => {
    assert.throws(f, (e: unknown) => {
      assert.ok(e instanceof SefiRefus);
      assert.equal(e.code, code);
      assert.match(e.message, motif);
      return true;
    });
  };

  it("refuse de construire un SCANORDO", () => {
    refuse(construireScanordo, "sfg_scor_absentes", /SFG SCOR/);
  });

  it("refuse de construire un en-tête SEH", () => {
    refuse(construireEnteteSeh, "sfg_scor_absentes", /SFG SCOR/);
  });

  it("refuse de construire le message SMTP du lot", () => {
    refuse(construireMessageScor, "sfg_scor_absentes", /SFG SCOR/);
  });
});

describe("Les deux exclusions explicites du corpus", () => {
  it("refuse la gravure sur CD-ROM, hors périmètre transporteur", () => {
    assert.throws(graverCdrom, (e: unknown) => {
      assert.equal((e as SefiRefus).code, "tt05_hors_perimetre");
      return true;
    });
  });

  it("refuse la diffusion vers un OCT", () => {
    // « Le processus de diffusion des lots de PJ vers un OCT ne doit pas être
    // implémenté par les éditeurs Transporteurs. » L'OCT n'est jamais imposé.
    assert.throws(diffuserVersOct, (e: unknown) => {
      assert.equal((e as SefiRefus).code, "oct_hors_perimetre");
      return true;
    });
  });
});
