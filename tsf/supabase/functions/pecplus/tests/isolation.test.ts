// =============================================================================
// L'isolement de PEC+.
//
// Trois modules coexistent désormais dans `supabase/functions/` : la chaîne B2
// gelée (`teletransmission`), SEFi, et PEC+. Ce fichier vérifie qu'aucun chemin
// ne relie PEC+ aux deux autres, dans un sens comme dans l'autre.
//
// Il vérifie aussi ce qui compte le plus ici : qu'aucun mot de passe ne peut se
// retrouver ailleurs que dans une session en mémoire.
// =============================================================================

import { strict as assert } from "node:assert";
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, it } from "node:test";

const ICI = dirname(fileURLToPath(import.meta.url));
const PECPLUS = join(ICI, "..");
const FONCTIONS = join(PECPLUS, "..");

function sources(dossier: string) {
  return readdirSync(dossier)
    .filter((n) => n.endsWith(".ts"))
    .map((n) => ({ nom: n, texte: readFileSync(join(dossier, n), "utf8") }));
}

function lignesDeCode(texte: string): string[] {
  return texte.split("\n").filter((l) => {
    const t = l.trimStart();
    return t !== "" && !t.startsWith("//") && !t.startsWith("*") && !t.startsWith("/*");
  });
}

const SOURCES_PECPLUS = sources(PECPLUS);

describe("Le module existe et se lit", () => {
  it("porte les fichiers attendus", () => {
    const noms = SOURCES_PECPLUS.map((s) => s.nom).sort();
    for (const attendu of [
      "client.ts", "config.ts", "enveloppe.ts", "erreurs.ts", "identifiants.ts",
      "index.ts", "message.ts", "traces.ts", "types.ts", "xml.ts",
    ]) {
      assert.ok(noms.includes(attendu), `${attendu} manque`);
    }
  });
});

describe("Aucun chemin entre les trois modules", () => {
  it("PEC+ n'importe rien de la chaîne B2 ni de SEFi", () => {
    const fautifs = SOURCES_PECPLUS.filter((s) =>
      lignesDeCode(s.texte).some((l) =>
        /from\s+["'][^"']*(teletransmission|\/sefi\/)/.test(l),
      ),
    );
    assert.deepEqual(fautifs.map((f) => f.nom), []);
  });

  it("ni la chaîne B2 ni SEFi n'importent quoi que ce soit de PEC+", () => {
    for (const module of ["teletransmission", "sefi"]) {
      const fautifs = sources(join(FONCTIONS, module)).filter((s) =>
        lignesDeCode(s.texte).some((l) => /from\s+["'][^"']*\/pecplus\//.test(l)),
      );
      assert.deepEqual(fautifs.map((f) => f.nom), [], `${module} importe du PEC+`);
    }
  });

  it("PEC+ ne remonte jamais au-dessus de son dossier", () => {
    const fautifs = SOURCES_PECPLUS.filter((s) =>
      lignesDeCode(s.texte).some((l) => /from\s+["']\.\.\//.test(l)),
    );
    assert.deepEqual(fautifs.map((f) => f.nom), []);
  });
});

describe("Le mot de passe ne va nulle part", () => {
  it("ne se lit dans aucune variable d'environnement", () => {
    const motif =
      /Deno\.env\.get\(\s*"([A-Z0-9_]*(?:PASSWORD|MOT_DE_PASSE|SECRET|TOKEN|IDENTIFIANT|LOGIN)[A-Z0-9_]*)"/g;
    const trouves: string[] = [];
    for (const s of SOURCES_PECPLUS) {
      for (const m of s.texte.matchAll(motif)) trouves.push(`${s.nom} → ${m[1]}`);
    }
    assert.deepEqual(trouves, [], "les identifiants viennent de la saisie, jamais de la configuration");
  });

  it("n'est jamais journalisé : le masquage est sur le seul chemin de sortie", () => {
    const client = readFileSync(join(PECPLUS, "client.ts"), "utf8");
    assert.match(client, /sansMotDePasse\(enveloppe\)/,
      "la requête journalisable doit passer par le masquage");
    // Le champ journalisé ne doit exister qu'une fois, et venir du masquage.
    const affectations = client.match(/requeteJournalisable\s*=/g) ?? [];
    assert.equal(affectations.length, 1, "un seul endroit fabrique la requête journalisable");
  });

  it("n'est stocké dans aucun champ public d'une session", () => {
    const identifiants = readFileSync(join(PECPLUS, "identifiants.ts"), "utf8");
    assert.match(identifiants, /#motDePasse/, "le mot de passe doit être un champ privé");
    assert.doesNotMatch(identifiants, /get\s+motDePasse/, "aucun accesseur ne doit le rendre");
  });
});

describe("Rien n'est écrit en dur", () => {
  it("aucune adresse de téléservice ne figure dans le code", () => {
    const interdits = ["ameli.fr", "qualiflps", "services-ps", "espacepro"];
    const trouves: string[] = [];
    for (const s of SOURCES_PECPLUS) {
      for (const l of lignesDeCode(s.texte)) {
        for (const motif of interdits) {
          if (l.includes(motif)) trouves.push(`${s.nom} → ${motif}`);
        }
      }
    }
    assert.deepEqual(trouves, []);
  });

  it("aucune adresse de courriel du GIE ne figure dans le code", () => {
    // L'adresse d'envoi des traces est dans le guide ; l'envoi est une action
    // humaine, et ce module n'expédie rien.
    const trouves = SOURCES_PECPLUS.filter((s) =>
      lignesDeCode(s.texte).some((l) => /@sesam-vitale\.fr/.test(l)),
    );
    assert.deepEqual(trouves.map((t) => t.nom), []);
  });
});

describe("Ce qui n'écrit pas dans le B2", () => {
  it("aucune source ne nomme une fonction du moteur B2", () => {
    const interdits = [
      "build_b2_file", "b2_flow", "b2_set", "record_transmission_attempt",
      "import_return_file", "prescriptions",
    ];
    const trouves: string[] = [];
    for (const s of SOURCES_PECPLUS) {
      for (const l of lignesDeCode(s.texte)) {
        for (const motif of interdits) {
          if (l.includes(motif)) trouves.push(`${s.nom} → ${motif}`);
        }
      }
    }
    assert.deepEqual(trouves, [],
      "le raccordement au B2 touche une chaîne gelée et doit être proposé avant d'être écrit");
  });

  it("le cadrage du centre gestionnaire calcule sans écrire", () => {
    const message = readFileSync(join(PECPLUS, "message.ts"), "utf8");
    assert.match(message, /export function centreGestionnairePourB2/);
    assert.match(message, /ne l'écrit nulle part/);
  });
});
