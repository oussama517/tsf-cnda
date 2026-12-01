// =============================================================================
// Configuration du module PEC+.
//
// CE QUI N'EST PAS ICI, ET NE DOIT JAMAIS Y ÊTRE
//
// Aucune adresse de téléservice, aucun numéro d'autorisation, aucun identifiant,
// et surtout aucun mot de passe. Les adresses vivent dans `pecplus_endpoints`,
// le reste dans `pecplus_settings` — sauf le mot de passe, qui ne vit nulle part
// ailleurs que dans la session en mémoire (SEL-MP-010 § 3.1).
// =============================================================================

/** Ce que Deno expose. Absent sous Node, où les tests fournissent la valeur. */
declare const Deno: { env: { get(nom: string): string | undefined } } | undefined;

function variable(nom: string): string | undefined {
  if (typeof Deno === "undefined") return undefined;
  return Deno.env.get(nom);
}

export interface ConfigPec {
  readonly environnement: "test" | "production";
  readonly delaiAppelMs: number;
}

const DEFAUTS: ConfigPec = { environnement: "test", delaiAppelMs: 30_000 };

export function lireConfig(): ConfigPec {
  const env = variable("PECPLUS_ENVIRONNEMENT");
  if (env !== undefined && env !== "test" && env !== "production") {
    throw new Error(
      `PECPLUS_ENVIRONNEMENT vaut « ${env} » : seules « test » et « production » sont admises.`,
    );
  }

  const delai = Number(variable("PECPLUS_DELAI_APPEL_MS") ?? DEFAUTS.delaiAppelMs);
  if (!Number.isFinite(delai) || delai <= 0) {
    throw new Error("PECPLUS_DELAI_APPEL_MS doit être un nombre de millisecondes positif.");
  }

  return {
    environnement: (env as "test" | "production" | undefined) ?? DEFAUTS.environnement,
    delaiAppelMs: delai,
  };
}
