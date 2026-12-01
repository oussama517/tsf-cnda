// =============================================================================
// Configuration du module SEFi.
//
// CE QUI N'EST PAS ICI, ET NE DOIT JAMAIS Y ÊTRE
//
// Aucune adresse de téléservice, aucun numéro d'autorisation, aucun identifiant
// de société. Ces valeurs vivent en base — `sefi_endpoints` pour les adresses,
// `sefi_settings` pour tout ce qui est propre à une société — parce qu'elles
// changent sans qu'on recompile, et parce qu'un test structurel doit pouvoir
// vérifier qu'aucune ne s'est glissée dans une source.
//
// Ce fichier ne porte que ce qui relève vraiment du déploiement : le nom de
// l'environnement et les délais.
// =============================================================================

/** Ce que Deno expose. Absent sous Node, où les tests fournissent la valeur. */
declare const Deno: { env: { get(nom: string): string | undefined } } | undefined;

function variable(nom: string): string | undefined {
  if (typeof Deno === "undefined") return undefined;
  return Deno.env.get(nom);
}

export interface ConfigSefi {
  /** Doit correspondre à une ligne de `sefi_endpoints`. */
  readonly environnement: "test" | "production";
  readonly delaiAppelMs: number;
  /** Identité du logiciel, pour le ContexteLPS. */
  readonly logiciel: {
    readonly nom: string;
    readonly version: string;
  };
}

const DEFAUTS: ConfigSefi = {
  environnement: "test",
  delaiAppelMs: 30_000,
  logiciel: { nom: "TSF", version: "1.0" },
};

export function lireConfig(): ConfigSefi {
  const env = variable("SEFI_ENVIRONNEMENT");
  if (env !== undefined && env !== "test" && env !== "production") {
    throw new Error(
      `SEFI_ENVIRONNEMENT vaut « ${env} » : seules « test » et « production » sont admises.`,
    );
  }

  const delai = Number(variable("SEFI_DELAI_APPEL_MS") ?? DEFAUTS.delaiAppelMs);
  if (!Number.isFinite(delai) || delai <= 0) {
    throw new Error("SEFI_DELAI_APPEL_MS doit être un nombre de millisecondes positif.");
  }

  return {
    environnement: (env as "test" | "production" | undefined) ?? DEFAUTS.environnement,
    delaiAppelMs: delai,
    logiciel: {
      nom: variable("SEFI_LOGICIEL_NOM") ?? DEFAUTS.logiciel.nom,
      version: variable("SEFI_LOGICIEL_VERSION") ?? DEFAUTS.logiciel.version,
    },
  };
}
