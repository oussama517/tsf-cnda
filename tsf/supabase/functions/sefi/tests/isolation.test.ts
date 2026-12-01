// =============================================================================
// L'isolement du module SEFi.
//
// Ce fichier ne vérifie aucun comportement : il vérifie qu'il n'existe PAS de
// chemin entre les deux voies. C'est le seul type de test qui empêche vraiment
// la régression, parce qu'un test de comportement ne remarque pas qu'on a créé
// un couplage — il le traverse sans rien dire.
//
// Le même parti que `source_unique.test.ts` côté transport, pour la même
// raison : ce qu'on veut garantir est une ABSENCE.
// =============================================================================

import { strict as assert } from "node:assert";
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, it } from "node:test";

const ICI = dirname(fileURLToPath(import.meta.url));
const SEFI = join(ICI, "..");
const TELETRANSMISSION = join(SEFI, "..", "teletransmission");

function sources(dossier: string) {
  return readdirSync(dossier)
    .filter((n) => n.endsWith(".ts"))
    .map((n) => ({ nom: n, texte: readFileSync(join(dossier, n), "utf8") }));
}

const SOURCES_SEFI = sources(SEFI);
const SOURCES_TELETRANSMISSION = sources(TELETRANSMISSION);

/** Les lignes de code, commentaires exclus. */
function lignesDeCode(texte: string): string[] {
  return texte
    .split("\n")
    .filter((l) => {
      const t = l.trimStart();
      return t !== "" && !t.startsWith("//") && !t.startsWith("*") && !t.startsWith("/*");
    });
}

describe("Le module existe et se lit", () => {
  it("porte les fichiers attendus", () => {
    const noms = SOURCES_SEFI.map((s) => s.nom).sort();
    for (const attendu of [
      "assertion.ts", "config.ts", "engine.ts", "enveloppe.ts",
      "erreurs.ts", "index.ts", "messages.ts", "scor.ts", "types.ts", "xml.ts",
    ]) {
      assert.ok(noms.includes(attendu), `${attendu} manque`);
    }
  });
});

describe("Aucun chemin entre les deux voies", () => {
  it("le module SEFi n'importe rien du module de transport B2", () => {
    const fautifs = SOURCES_SEFI.filter((s) =>
      lignesDeCode(s.texte).some((l) => /from\s+["'][^"']*teletransmission/.test(l)),
    );
    assert.deepEqual(
      fautifs.map((f) => f.nom),
      [],
      "un import vers la chaîne B2 gelée créerait exactement le couplage qu'on s'interdit",
    );
  });

  it("le module de transport B2 n'importe rien du module SEFi", () => {
    const fautifs = SOURCES_TELETRANSMISSION.filter((s) =>
      lignesDeCode(s.texte).some((l) => /from\s+["'][^"']*\/sefi\//.test(l)),
    );
    assert.deepEqual(
      fautifs.map((f) => f.nom),
      [],
      "le B2 est gelé : rien de SEFi ne doit y entrer",
    );
  });

  it("le module SEFi ne remonte jamais au-dessus de son dossier", () => {
    // `../` dans un import sortirait du module. Les seules exceptions légitimes
    // sont dans tests/, qui remonte d'un cran vers le module lui-même.
    const fautifs = SOURCES_SEFI.filter((s) =>
      lignesDeCode(s.texte).some((l) => /from\s+["']\.\.\//.test(l)),
    );
    assert.deepEqual(fautifs.map((f) => f.nom), []);
  });
});

describe("Rien n'est écrit en dur", () => {
  it("aucune adresse de téléservice ne figure dans le code", () => {
    // Elles vivent dans `sefi_endpoints`, avec leur source citée. Une adresse
    // en dur est une adresse qu'on ne peut pas corriger sans redéployer.
    const interdits = ["ameli.fr", "qualiflps", "services-ps", "cnqd.cnamts.fr", "alcor"];
    const trouves: string[] = [];
    for (const s of SOURCES_SEFI) {
      for (const ligne of lignesDeCode(s.texte)) {
        for (const motif of interdits) {
          if (ligne.includes(motif)) trouves.push(`${s.nom} → ${motif}`);
        }
      }
    }
    assert.deepEqual(trouves, []);
  });

  it("aucun identifiant, certificat ou secret ne se lit dans l'environnement", () => {
    const motif =
      /Deno\.env\.get\(\s*"([A-Z0-9_]*(?:CERTIFICAT|CERTIFICATE|SECRET|PASSWORD|TOKEN|AUTORISATION|CARTE|CPX)[A-Z0-9_]*)"/g;
    const trouves: string[] = [];
    for (const s of SOURCES_SEFI) {
      for (const m of s.texte.matchAll(motif)) trouves.push(`${s.nom} → ${m[1]}`);
    }
    assert.deepEqual(trouves, [], "ces valeurs vivent en base, jamais dans l'environnement");
  });

  it("aucun numéro de facturation réel ne figure hors des fixtures", () => {
    // Les valeurs du mémento CNDA n'ont leur place que dans tests/fixtures.ts.
    const fautifs = SOURCES_SEFI.filter((s) => /\b99\d{7}\b/.test(s.texte));
    assert.deepEqual(fautifs.map((f) => f.nom), []);
  });
});

describe("Ce qui ne peut pas être fait ne prétend pas l'être", () => {
  it("aucune source du module n'émet de requête réseau", () => {
    // Tant qu'aucune assertion PS ne peut être produite, un `fetch` serait un
    // appel voué au rejet — et le rejet arriverait bien après le refus qu'on
    // sait donner tout de suite.
    const fautifs = SOURCES_SEFI.filter((s) =>
      lignesDeCode(s.texte).some((l) => /\bfetch\s*\(/.test(l)),
    );
    assert.deepEqual(
      fautifs.map((f) => f.nom),
      [],
      "le module prépare des messages ; il n'en envoie aucun",
    );
  });

  it("le fournisseur d'assertion par défaut refuse, et dit pourquoi", () => {
    const assertion = readFileSync(join(SEFI, "assertion.ts"), "utf8");
    assert.match(assertion, /assertion_indisponible/);
    assert.match(assertion, /CryptoLib/);
    // Aucune fabrication locale d'assertion : ce serait produire un message que
    // le téléservice rejetterait.
    assert.doesNotMatch(assertion, /class\s+AssertionLocale/);
  });

  it("la couche SCOR refuse tout ce qui demanderait un format inconnu", () => {
    const scor = readFileSync(join(SEFI, "scor.ts"), "utf8");
    for (const fonction of [
      "construireScanordo", "construireEnteteSeh", "construireMessageScor",
    ]) {
      assert.match(
        scor,
        new RegExp(`export function ${fonction}\\(\\): never`),
        `${fonction} doit refuser, pas deviner`,
      );
    }
    assert.match(scor, /sfg_scor_absentes/);
  });
});
