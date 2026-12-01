// =============================================================================
// Confrontation aux exemples OFFICIELS du GIE.
//
// C'est le test qui vaut tous les autres : notre requête est comparée, balise
// par balise, à celle que le GIE publie, et nos lecteurs sont éprouvés sur ses
// réponses. Une implémentation qui ne se vérifie qu'elle-même ne prouve rien.
//
// LES EXEMPLES NE SONT PAS DANS LE DÉPÔT
//
// Le corpus PEC+ porte la mention « ne peut être diffusé sans l'autorisation
// d'une personne habilitée au GIE SESAM-Vitale ». Ces fichiers restent donc
// dehors, et ce test lit le dossier que TSF_PEC_EXEMPLES désigne :
//
//   TSF_PEC_EXEMPLES="…/Exemples_ServicePECB2_EXP_4.0.1_v2" node --test …
//
// Sans cette variable, le test se déclare ignoré plutôt que d'échouer : une
// machine qui n'a pas le package doit pouvoir faire tourner la suite.
// =============================================================================

import { strict as assert } from "node:assert";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, it } from "node:test";

import { aplatir, construireRequete, lireReponse } from "../message.ts";
import { lireFault } from "../erreurs.ts";
import { lireDocument, trouver } from "../xml.ts";
import { DEMANDE } from "./fixtures.ts";

const DOSSIER = process.env.TSF_PEC_EXEMPLES;
const DISPONIBLE = Boolean(DOSSIER && existsSync(DOSSIER));

/** La forme d'un arbre : noms locaux imbriqués, sans les valeurs. */
function forme(noeud: { local: string; enfants: { local: string }[] }): unknown {
  const n = noeud as { local: string; enfants: never[] };
  return n.enfants.length === 0 ? n.local : { [n.local]: n.enfants.map(forme) };
}

describe("Exemples officiels du GIE", { skip: DISPONIBLE ? false : "TSF_PEC_EXEMPLES n'est pas défini" }, () => {
  const fichiers = DISPONIBLE ? readdirSync(DOSSIER!) : [];
  const requetes = fichiers.filter((f) => f.endsWith("_Request.xml"));
  const reponses = fichiers.filter((f) => f.endsWith("_Response.xml"));
  const lire = (f: string) => readFileSync(join(DOSSIER!, f), "utf8");

  it("trouve les dix exemples", () => {
    assert.equal(requetes.length, 5, `requêtes trouvées : ${requetes.join(", ")}`);
    assert.equal(reponses.length, 5, `réponses trouvées : ${reponses.join(", ")}`);
  });

  it("produit exactement la forme du corps officiel", () => {
    // On compare la STRUCTURE, pas les valeurs : les exemples portent leurs
    // propres dates et leur propre bénéficiaire.
    const officiel = requetes.find((f) => f.includes("ALD"));
    assert.ok(officiel, "l'exemple ALD est attendu");

    const attendu = trouver(lireDocument(lire(officiel)), "SE_ACQMODALITEPECB2TRANSP");
    const obtenu = trouver(lireDocument(construireRequete(DEMANDE)), "SE_ACQMODALITEPECB2TRANSP");
    assert.ok(attendu && obtenu);
    assert.deepEqual(forme(obtenu), forme(attendu));
  });

  it("lit chaque réponse officielle sans rien deviner", () => {
    for (const f of reponses) {
      const brut = lire(f);
      const faute = lireFault(brut);
      if (faute) continue; // aucune des cinq n'en est une, mais on ne le suppose pas
      const r = lireReponse(brut);
      const d = aplatir(r);
      assert.ok(r.couvertures.length >= 1, `${f} : au moins une couverture attendue`);
      assert.notEqual(d.grandRegime, "", `${f} : le code régime est toujours renseigné`);
      assert.notEqual(d.natureAssurance, "", `${f} : la nature d'assurance est toujours renseignée`);
      assert.ok(d.taux !== null, `${f} : le taux est toujours renseigné`);
    }
  });

  it("distingue l'AMC dans les seules situations qui en portent une", () => {
    // « Dans cette version du service PEC+, la part complémentaire est gérée
    // uniquement en cas de CMU-C, ACS A, ACS B, ACS C ou d'AME. »
    for (const f of reponses) {
      const brut = lire(f);
      if (lireFault(brut)) continue;
      const d = aplatir(lireReponse(brut));
      const aUneAmc = d.organismeComplementaire !== "";
      const situationParticuliere = d.situation !== "";
      assert.equal(
        aUneAmc, situationParticuliere,
        `${f} : une occurrence AMC ne va qu'avec une situation particulière`,
      );
    }
  });

  it("retrouve le type de contrat qui correspond à la situation", () => {
    const attendus: Record<string, string> = {
      "AME": "00", "CMU-C": "89", "ACS A": "91", "ACS B": "92", "ACS C": "93",
    };
    for (const f of reponses) {
      const brut = lire(f);
      if (lireFault(brut)) continue;
      const d = aplatir(lireReponse(brut));
      if (d.situation === "") continue;
      const attendu = attendus[d.situation];
      if (!attendu) continue;
      assert.equal(d.typeContrat, attendu, `${f} : ${d.situation} attend le contrat ${attendu}`);
    }
  });
});
