// =============================================================================
// Erreurs techniques et erreurs fonctionnelles.
//
// LE CORPUS SÉPARE NETTEMENT LES DEUX, ET LES TRAITEMENTS DIFFÈRENT
//
// FACT-SFG-030 § 2.3 : « les erreurs de type fonctionnel propres aux services
// en ligne sont présentées dans les éléments de type "Diagnostic" ou "Message" ».
// Elles arrivent dans une réponse valide, et la consigne générale CG_PG001
// impose de les AFFICHER au transporteur avec leur préconisation de traitement.
//
// Les erreurs techniques arrivent dans un `soap:Fault`, dont la charge est
// `siram:Erreur` — un texte porteur de trois attributs : `severite`, `code`,
// `messageID` (schema_faultSOAP_V01_01.xsd).
//
// TROIS RÈGLES DE REPRISE, ET TROIS SEULEMENT
//
// Le corpus n'en décrit pas d'autres, et ce module n'en invente pas.
// =============================================================================

import { lireDocument, trouver } from "./xml.ts";

export type Severite = "information" | "avertissement" | "erreur" | "fatale";

export interface ErreurTechnique {
  readonly code: string;
  readonly message: string;
  readonly severite: Severite | null;
  readonly messageId: string | null;
}

const SEVERITES: readonly string[] = ["information", "avertissement", "erreur", "fatale"];

/**
 * Lit un `soap:Fault`, s'il y en a un.
 *
 * Rend null quand la réponse n'en contient pas — ce qui ne veut pas dire
 * qu'elle est bonne, seulement qu'elle n'a pas échoué techniquement.
 */
export function lireFault(xml: string): ErreurTechnique | null {
  let racine;
  try {
    racine = lireDocument(xml);
  } catch {
    // Une réponse illisible EST une erreur technique, et il faut le dire plutôt
    // que de laisser remonter une exception d'analyse XML.
    return {
      code: "reponse_illisible",
      message: "La réponse n'est pas un document XML exploitable.",
      severite: "fatale",
      messageId: null,
    };
  }

  const fault = trouver(racine, "Fault");
  if (!fault) return null;

  const erreur = trouver(fault, "Erreur");
  if (erreur) {
    const severite = erreur.attributs["severite"];
    return {
      code: erreur.attributs["code"] ?? "",
      message: erreur.texte.trim(),
      // Le XSD type `severite` en QName : un préfixe est possible, on ne garde
      // que la partie locale, et on refuse une valeur hors énumération plutôt
      // que de la transmettre telle quelle.
      severite: severiteConnue(severite),
      messageId: erreur.attributs["messageID"] ?? null,
    };
  }

  // Un Fault SOAP sans charge `siram:Erreur` : on retient ce que SOAP 1.2
  // impose, `Code/Value` et `Reason/Text`.
  const code = trouver(fault, "Value");
  const raison = trouver(fault, "Text");
  return {
    code: code ? code.texte.trim() : "soap_fault",
    message: raison ? raison.texte.trim() : "",
    severite: null,
    messageId: null,
  };
}

function severiteConnue(brut: string | undefined): Severite | null {
  if (!brut) return null;
  const local = brut.includes(":") ? brut.slice(brut.indexOf(":") + 1) : brut;
  return SEVERITES.includes(local) ? (local as Severite) : null;
}

// ---------------------------------------------------------------------------
// Les trois règles de reprise
// ---------------------------------------------------------------------------

/**
 * L'erreur technique qui commande un second appel identique.
 *
 * PDT-INF-293 v3.04, repris dans FACT-SFG-032 § 2.3.4 : « en cas de réception
 * de l'erreur technique siram_40 - desir_1020 en retour d'un appel au service
 * WS_FT3 "valider une FEL", le LPS doit présenter à nouveau automatiquement,
 * i.e. de façon transparente pour le Transporteur, cette FEL au service SANS
 * MODIFICATION DU N° DE FACTURE NI DU N° DE LOT ».
 */
export const DOUBLE_APPEL = { siram: "siram_40", desir: "desir_1020" } as const;

/**
 * « Le numéro de la facture est déjà utilisé ». Reçue au SECOND appel, elle
 * signifie que le premier avait abouti : la FEL est réputée validée.
 */
export const ERR_FACTURE_DEJA_UTILISEE = "ERR_FT_015";

/**
 * « Lot déjà en traitement ». FACT-SFG-032 § 2.3.4 CE2 : le LPS doit
 * incrémenter le numéro de lot en cours et resoumettre la FEL à la validation.
 */
export const ERR_LOT_EN_TRAITEMENT = "ERR_FT_007";

export function exigeSecondAppel(erreur: ErreurTechnique | null): boolean {
  if (!erreur) return false;
  // Les deux jetons sont cherchés dans TOUT ce que porte le Fault : le corpus
  // écrit la paire « siram_40 - desir_1020 » sans dire lequel des attributs la
  // porte, et le schéma en offre trois — `code`, `messageID`, et le texte.
  const brut = [erreur.code, erreur.messageId ?? "", erreur.message]
    .join(" ")
    .toLowerCase();
  return brut.includes(DOUBLE_APPEL.siram) && brut.includes(DOUBLE_APPEL.desir);
}

export function estFactureDejaUtilisee(codes: readonly string[]): boolean {
  return codes.some((c) => c.toUpperCase() === ERR_FACTURE_DEJA_UTILISEE);
}

export function estLotEnTraitement(codes: readonly string[]): boolean {
  return codes.some((c) => c.toUpperCase() === ERR_LOT_EN_TRAITEMENT);
}

/** Ce que le LPS doit faire ensuite. */
export type Suite =
  | { readonly action: "valide" }
  | { readonly action: "rejouer_identique"; readonly motif: string }
  | { readonly action: "incrementer_lot"; readonly motif: string }
  | { readonly action: "afficher"; readonly motif: string };

/**
 * La décision, pour un retour de WS_FT3.
 *
 * `tentative` vaut 1 pour le premier appel, 2 pour le rejeu. La distinction est
 * essentielle : `ERR_FT_015` au SECOND appel vaut validation, alors qu'au
 * premier c'est une erreur ordinaire à afficher.
 */
export function suiteApresValidation(
  tentative: 1 | 2,
  erreurTechnique: ErreurTechnique | null,
  codesFonctionnels: readonly string[],
  accuseRecu: boolean,
): Suite {
  if (accuseRecu) return { action: "valide" };

  if (estLotEnTraitement(codesFonctionnels)) {
    return {
      action: "incrementer_lot",
      motif: `${ERR_LOT_EN_TRAITEMENT} — lot déjà en traitement : incrémenter le numéro de lot et resoumettre (FACT-SFG-032 § 2.3.4 CE2).`,
    };
  }

  if (tentative === 1 && exigeSecondAppel(erreurTechnique)) {
    return {
      action: "rejouer_identique",
      motif: `${DOUBLE_APPEL.siram} - ${DOUBLE_APPEL.desir} — représenter la même FEL sans changer le numéro de facture ni le numéro de lot (PDT-INF-293 v3.04).`,
    };
  }

  if (tentative === 2 && estFactureDejaUtilisee(codesFonctionnels)) {
    return {
      action: "valide",
    };
  }

  return {
    action: "afficher",
    motif:
      erreurTechnique?.message ||
      (codesFonctionnels.length > 0
        ? `Diagnostics : ${codesFonctionnels.join(", ")}`
        : "Ni accusé de réception ni erreur identifiée."),
  };
}
