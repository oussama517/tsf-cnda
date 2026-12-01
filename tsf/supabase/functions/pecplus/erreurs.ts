// =============================================================================
// Les erreurs de PEC+ — annexe 1 de SEL-MP-010.
//
// TROIS CONSIGNES D'AFFICHAGE, ET ELLES SONT PRÉCISES
//
//   * « En cas d'erreur remontée par le service, le LPS affiche une fenêtre
//     contenant le libellé de l'erreur (colonne fault SOAP/Reason), sans
//     traitement, et suivi du code entre parenthèses. »
//
//   * « Le progiciel doit donner accès au détail de l'erreur (colonne Detail)
//     au PS qui souhaite obtenir un complément d'information. »
//
//   * Annexe A1-3 : toute erreur non décrite conduit à un message fixe, avec le
//     code remonté, ou 999 « si aucun code erreur n'est fourni par le système ».
//
// UN PIÈGE DU FORMAT, SIGNALÉ PAR LE GUIDE LUI-MÊME
//
// « Le code erreur est préfixé par le nom de l'espace de nommage. Par exemple,
// pour une déclaration xmlns:soapenv="…", le code erreur est préfixé par soapenv
// (par exemple : soapenv:10). Attention, le nom de l'espace de nommage peut
// varier. » On retire donc le préfixe, quel qu'il soit.
// =============================================================================

import { lireDocument, trouver, tous } from "./xml.ts";

export type FamilleErreur =
  | "metier"      // soap:Fault de code Sender, pec_ps_*
  | "technique"   // soap:Fault de code Receiver, siram_*/pec_err_*
  | "ssl"         // négociation TLS, hors HTTP/SOAP
  | "inconnue";   // annexe A1-3

export interface ErreurPec {
  /** Le Subcode/Value, préfixe d'espace de noms retiré. */
  readonly code: string;
  /** Le Reason/Text, à afficher tel quel. */
  readonly libelle: string;
  /** Le Detail, à rendre accessible sur demande. */
  readonly detail: string;
  readonly severite: string;
  readonly famille: FamilleErreur;
  /** Vrai quand l'erreur porte sur les identifiants, et compte donc dans les trois essais. */
  readonly authentification: boolean;
}

/** Le code de repli imposé par l'annexe A1-3. */
export const CODE_INCONNU = "999";
/** Le code d'une erreur SSL, annexe A1-1. */
export const CODE_SSL = "990";

/**
 * `siram_20` — « Vous ne disposez pas des droits suffisants pour accéder à ce
 * service. » C'est le refus de droits, et le seul de la liste qui puisse tenir
 * à l'identifiant employé.
 */
const CODES_AUTHENTIFICATION = new Set(["siram_20"]);

/** Retire le préfixe d'espace de noms d'un code de faute. */
export function sansPrefixe(code: string): string {
  const i = code.indexOf(":");
  return i === -1 ? code : code.slice(i + 1);
}

/**
 * Lit un `soap:Fault`, s'il y en a un. Rend null quand la réponse n'en a pas.
 *
 * Une réponse illisible EST une erreur : la rendre comme telle vaut mieux que
 * de laisser remonter une exception d'analyse XML, qui ferait passer un
 * problème de transport pour un défaut du module.
 */
export function lireFault(xml: string): ErreurPec | null {
  let racine;
  try {
    racine = lireDocument(xml);
  } catch {
    return {
      code: CODE_INCONNU,
      libelle: messageDeRepli(CODE_INCONNU),
      detail: "La réponse n'est pas un document XML exploitable.",
      severite: "",
      famille: "inconnue",
      authentification: false,
    };
  }

  const fault = trouver(racine, "Fault");
  if (!fault) return null;

  // SOAP 1.2 : Code/Value porte Sender ou Receiver, Code/Subcode/Value porte le
  // code applicatif. C'est le second qui nous intéresse.
  const valeurs = tous(trouver(fault, "Code") ?? fault, "Value");
  const familleBrute = sansPrefixe(valeurs[0]?.texte.trim() ?? "");
  const subcode = trouver(fault, "Subcode");
  const codeBrut = subcode
    ? sansPrefixe(trouver(subcode, "Value")?.texte.trim() ?? "")
    : "";

  const raison = trouver(fault, "Reason");
  const libelle = raison ? (trouver(raison, "Text")?.texte.trim() ?? "") : "";

  const detailNoeud = trouver(fault, "Detail");
  const detailErreur = detailNoeud ? trouver(detailNoeud, "Erreur") : null;

  const code = codeBrut !== "" ? codeBrut : CODE_INCONNU;

  return {
    code,
    libelle: libelle !== "" ? libelle : messageDeRepli(code),
    detail: detailErreur
      ? `${detailErreur.attributs["code"] ?? ""} — ${detailErreur.texte.trim()}`.trim()
      : (detailNoeud?.texte.trim() ?? ""),
    severite: detailErreur?.attributs["severite"] ?? "",
    famille: familleBrute === "Receiver" ? "technique" : "metier",
    authentification: CODES_AUTHENTIFICATION.has(code),
  };
}

/** Une erreur de négociation SSL, qui n'a ni réponse HTTP ni SOAP. */
export function erreurSsl(detail = ""): ErreurPec {
  return {
    code: CODE_SSL,
    libelle: "Erreur générique de connexion SSL",
    detail,
    severite: "",
    famille: "ssl",
    authentification: false,
  };
}

/**
 * Le message de l'annexe A1-3, mot pour mot.
 *
 * « Service PEC+ : une erreur est survenue lors de l'appel au service. La
 * demande n'a pas pu aboutir. Contactez votre support technique si l'erreur
 * persiste. (Erreur code XXX). »
 */
export function messageDeRepli(code: string): string {
  return (
    "Service PEC+ : une erreur est survenue lors de l'appel au service. " +
    "La demande n'a pas pu aboutir. Contactez votre support technique si l'erreur " +
    `persiste. (Erreur code ${code || CODE_INCONNU}).`
  );
}

/**
 * Ce que le LPS affiche : le libellé, puis le code entre parenthèses.
 *
 * « Sans traitement » — on ne reformule pas, on ne traduit pas, on n'abrège pas.
 */
export function messageAAfficher(erreur: ErreurPec): string {
  return `${erreur.libelle} (${erreur.code})`;
}
