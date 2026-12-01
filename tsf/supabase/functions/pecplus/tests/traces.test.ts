// =============================================================================
// Le fichier de traces — SEL-MP-010 § 3.4.
//
// L'ordre des colonnes, leurs noms, le séparateur et le nom du fichier sont
// normatifs : ce sont eux que le GIE lit pour le bilan de présérie.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import {
  ANONYME,
  COLONNES,
  ENTETES,
  SEPARATEUR,
  champ,
  fichier,
  horodatage,
  ligne,
  nomFichier,
  objetCourriel,
} from "../traces.ts";

describe("Les colonnes", () => {
  it("sont au nombre de vingt-neuf, dans l'ordre du guide", () => {
    assert.equal(COLONNES.length, 29);
    assert.equal(COLONNES[0].code, "NAME_ID");
    assert.equal(COLONNES[0].entete, "IdentUtilisateur");
    assert.equal(COLONNES[28].code, "ID_MERR");
    assert.equal(COLONNES[28].entete, "MotifErreurServicePEC");
  });

  it("commencent par l'identité, l'horodatage, puis les entrées, puis les sorties", () => {
    const codes = COLONNES.map((c) => c.code);
    assert.deepEqual(codes.slice(0, 4), ["NAME_ID", "MES_ID", "DH_REQ", "DH_REP"]);
    assert.equal(codes.indexOf("ID_DPEL"), 4, "les données d'entrée suivent l'horodatage");
    assert.ok(codes.indexOf("ID_CGR") > codes.indexOf("ID_IATMP"),
      "les données de sortie suivent les données d'entrée");
  });

  it("n'exposent ni NIR ni date de naissance", () => {
    // « Le NIR et la date de naissance seront remplacés par des X. » Ils ne sont
    // pas conservés du tout : l'anonymat est structurel, pas déclaratif.
    for (const c of COLONNES) {
      assert.doesNotMatch(c.entete, /NIR|DateNai|Naissance/i, `${c.entete} ne devrait pas exister`);
    }
    assert.equal(ANONYME, "X");
  });
});

describe("Le format CSV", () => {
  it("sépare par un point-virgule", () => {
    assert.equal(SEPARATEUR, ";");
  });

  it("met entre guillemets une valeur qui contient le séparateur", () => {
    // Les libellés d'erreur du service en contiennent : sans échappement, le
    // fichier compterait une colonne de plus sur ces lignes-là.
    assert.equal(champ("a;b"), '"a;b"');
    assert.equal(champ('il dit "non"'), '"il dit ""non"""');
    assert.equal(champ("simple"), "simple");
    assert.equal(champ(null), "");
  });

  it("écrit les en-têtes en premier enregistrement", () => {
    const f = fichier([]);
    assert.equal(f, ENTETES.join(SEPARATEUR));
    assert.match(f, /^IdentUtilisateur;MessageID;/);
  });

  it("écrit une ligne dans l'ordre des colonnes", () => {
    const l = ligne({
      IdentUtilisateur: "992512345",
      MessageID: "m-1",
      DE_PEC_007_CodePrestation: "TXI",
      MotifErreurServicePEC: "",
    });
    const cases = l.split(SEPARATEUR);
    assert.equal(cases.length, 29);
    assert.equal(cases[0], "992512345");
    assert.equal(cases[1], "m-1");
    assert.equal(cases[6], "TXI");
  });
});

describe("L'horodatage", () => {
  it("suit le format AAAAMMJJhhmmssxxxxxx", () => {
    const t = horodatage(new Date(Date.UTC(2026, 8, 3, 14, 2, 11, 45)));
    assert.equal(t, "20260903140211045000");
    assert.equal(t.length, 20);
  });

  it("garde une longueur constante, quel que soit l'instant", () => {
    // « Toutes les données DateHeureRequetePEC doivent être de la même
    // longueur. »
    const a = horodatage(new Date(Date.UTC(2026, 0, 1, 0, 0, 0, 0)));
    const b = horodatage(new Date(Date.UTC(2026, 11, 31, 23, 59, 59, 999)));
    assert.equal(a.length, b.length);
  });
});

describe("Le nom du fichier", () => {
  it("suit le gabarit de l'exemple du guide", () => {
    const nom = nomFichier({
      nomLogiciel: "ADEMIS",
      versionLogiciel: "V3",
      creeLe: new Date(2014, 10, 23),
      increment: 1,
      uuidInstance: "2404a520-e12b-3ad4-a710-64562a440120",
    });
    assert.equal(
      nom,
      "PECTPIACS_traces_ADEMIS_V3_20141123_1_2404a520-e12b-3ad4-a710-64562a440120.csv",
    );
  });
});

describe("L'objet du courriel", () => {
  it("suit le gabarit de l'exemple du guide", () => {
    assert.equal(
      objetCourriel("GIE_SV", new Date(2014, 10, 3), new Date(2014, 10, 9)),
      "[PECTPIACS] GIE_SV - Traces_période du 20141103 au 20141109",
    );
  });
});
