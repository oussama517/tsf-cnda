// =============================================================================
// L'enveloppe SOAP de PEC+.
//
// Tout ce qui suit est LU dans le contrat et dans les exemples officiels :
//
//   * SOAP 1.2 — `<soap12:binding style="document" …>` dans
//     ServicePECB2_EXP_4.0.4.wsdl. Espace de noms de l'enveloppe :
//     http://www.w3.org/2003/05/soap-envelope.
//
//   * L'action — `urn:servicepecb2:4.0.1:calculer`, recopiée de l'attribut
//     `soapAction`. Elle garde « 4.0.1 » dans le WSDL 4.0.4 : c'est la valeur du
//     contrat, on ne la corrige pas.
//
//   * Quatre en-têtes. Le WSDL les DÉCLARE dans l'ordre Security, ContexteLPS,
//     MessageID, ContexteBAM ; les dix exemples officiels les ÉMETTENT dans
//     l'ordre ContexteBAM, MessageID, Action, ContexteLPS, Security. Les
//     en-têtes SOAP ne sont pas ordonnés, et c'est l'exemple qui montre ce que
//     le service reçoit réellement : on suit l'exemple.
//
//   * L'en-tête WS-Addressing `Action`, présent dans tous les exemples en plus
//     de l'en-tête HTTP. PDT-INF-219 v1.1 explique comment l'obtenir des piles
//     Java et .NET ; nous l'écrivons directement.
//
//   * Les versions des contextes — `ContexteBAM Version="01_02"` et
//     `ContexteLPS Version="01_00"`, exactement comme dans les exemples et comme
//     le nomment les XSD livrés.
//
//   * `wsse:Security` porte un `UsernameToken` avec `Username` et `Password`.
//     Il n'y a ni signature ni assertion SAML : la protection est celle du
//     transport TLS.
// =============================================================================

import { document, element, optionnel, sequence, texte } from "./xml.ts";
import type { Identifiants } from "./identifiants.ts";

export const NS = {
  soap: "http://www.w3.org/2003/05/soap-envelope",
  wsa: "http://www.w3.org/2005/08/addressing",
  wsse: "http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd",
  ctxbam: "urn:siram:bam:ctxbam",
  ctxlps: "urn:siram:lps:ctxlps",
  requete: "urn:ir:se_acqmodalitepecb2transp",
  reponse: "urn:ir:se_modalitepecb2transp",
  prescription: "urn:siram:prescription",
  facturation: "urn:siram:pn:facturation",
} as const;

export const ACTION = "urn:servicepecb2:4.0.1:calculer";

export const VERSION_CTX_BAM = "01_02";
export const VERSION_CTX_LPS = "01_00";

/**
 * L'identité du logiciel, portée par le ContexteLPS.
 *
 * `IDAM` porte le numéro d'autorisation délivré par le CNDA, et son attribut
 * `R` vaut « 4 » : c'est le type de numéro d'autorisation que SEL-MP-010 § 3.2
 * impose, et l'exemple officiel l'écrit ainsi.
 */
export interface IdentiteLogiciel {
  readonly numeroAutorisation: string;
  readonly version: string;
  readonly instance: string;
  readonly nom: string;
}

export interface ContextePec {
  /** Identifiant unique du contexte BAM. */
  readonly idBam: string;
  /** Identifiant unique du contexte LPS. */
  readonly idLps: string;
  /** Horodatage des deux contextes, forme xsd:dateTime. */
  readonly temps: string;
  /**
   * Le n° d'émetteur.
   *
   * SEL-MP-010 § 3.1 : « dans les contextes LPS et BAM, le n° d'émetteur doit
   * être renseigné uniquement avec l'identifiant (ou login) utilisé par le
   * Transporteur pour se connecter à Espace pro ».
   */
  readonly emetteur: string;
  /**
   * `DateRef` du contexte BAM.
   *
   * « Attention : cet élément doit être identique à DE_PEC_006 » — la date de
   * réalisation de la prestation.
   */
  readonly dateReference: string;
  readonly grandRegime?: string;
  /** « Doit être identique à DE_PEC_001 ». */
  readonly nirAssure: string;
  /** « Doit être identique à DE_PEC_002 ». */
  readonly cleNirAssure: string;
  /** « Doit être identique à DE_PEC_003 ». */
  readonly dateNaissance: string;
  /** « Doit être identique à DE_PEC_004 ». */
  readonly rangNaissance: number;
  readonly logiciel: IdentiteLogiciel;
}

function contexteBam(ctx: ContextePec): string {
  return element(
    "ctxbam:ContexteBAM",
    { "xmlns:ctxbam": NS.ctxbam, Version: VERSION_CTX_BAM },
    sequence(
      texte("ctxbam:Id", ctx.idBam),
      texte("ctxbam:Temps", ctx.temps),
      texte("ctxbam:Emetteur", ctx.emetteur),
      texte("ctxbam:DateRef", ctx.dateReference),
      element(
        "ctxbam:COUVERTURE",
        {},
        sequence(
          optionnel("ctxbam:GrandRegime", ctx.grandRegime),
          element(
            "ctxbam:ASSURE",
            {},
            element(
              "ctxbam:Id",
              {},
              sequence(
                texte("ctxbam:Num", ctx.nirAssure),
                texte("ctxbam:Cle", ctx.cleNirAssure),
              ),
            ),
          ),
          element(
            "ctxbam:BENEFICIAIRE",
            {},
            sequence(
              texte("ctxbam:DateNai", ctx.dateNaissance),
              texte("ctxbam:Rang", String(ctx.rangNaissance)),
            ),
          ),
        ),
      ),
    ),
  );
}

function contexteLps(ctx: ContextePec): string {
  const l = ctx.logiciel;
  return element(
    "ctxlps:ContexteLPS",
    { "xmlns:ctxlps": NS.ctxlps, Version: VERSION_CTX_LPS },
    sequence(
      texte("ctxlps:Id", ctx.idLps),
      texte("ctxlps:Temps", ctx.temps),
      texte("ctxlps:Emetteur", ctx.emetteur),
      element(
        "ctxlps:LPS",
        {},
        sequence(
          element("ctxlps:IDAM", { R: "4" }, l.numeroAutorisation),
          texte("ctxlps:Version", l.version),
          texte("ctxlps:Instance", l.instance),
          texte("ctxlps:Nom", l.nom),
        ),
      ),
    ),
  );
}

function securite(identifiants: Identifiants): string {
  return element(
    "wsse:Security",
    { "xmlns:wsse": NS.wsse },
    element(
      "wsse:UsernameToken",
      {},
      sequence(
        texte("wsse:Username", identifiants.login),
        texte("wsse:Password", identifiants.motDePasse),
      ),
    ),
  );
}

export interface Enveloppe {
  readonly messageId: string;
  readonly contexte: ContextePec;
  readonly identifiants: Identifiants;
  /** Le corps, déjà sérialisé : SE_ACQMODALITEPECB2TRANSP. */
  readonly corps: string;
}

export function monterEnveloppe(e: Enveloppe): string {
  const entete = element(
    "soap:Header",
    {},
    sequence(
      contexteBam(e.contexte),
      element("wsa:MessageID", { "xmlns:wsa": NS.wsa }, e.messageId),
      element("wsa:Action", { "xmlns:wsa": NS.wsa }, ACTION),
      contexteLps(e.contexte),
      securite(e.identifiants),
    ),
  );

  return document(
    element(
      "soap:Envelope",
      { "xmlns:soap": NS.soap },
      sequence(entete, element("soap:Body", {}, e.corps)),
    ),
  );
}

/**
 * Le type de contenu d'une requête SOAP 1.2.
 *
 * En 1.2 l'action est un paramètre du type de contenu, pas un en-tête HTTP
 * `SOAPAction` : c'est la confusion qui casse le plus souvent un premier appel.
 */
export function typeDeContenu(): string {
  return `application/soap+xml; charset=utf-8; action="${ACTION}"`;
}

/**
 * Masque le mot de passe dans une enveloppe, pour tout ce qui sera conservé.
 *
 * La requête brute est journalisée ; le mot de passe n'a rien à y faire. Le
 * masquage est fait ici plutôt qu'au moment d'écrire, pour qu'il n'existe aucun
 * chemin qui journalise l'enveloppe sans passer par lui.
 */
export function sansMotDePasse(enveloppe: string): string {
  return enveloppe.replace(
    /(<(?:\w+:)?Password[^>]*>)[\s\S]*?(<\/(?:\w+:)?Password>)/g,
    "$1********$2",
  );
}
