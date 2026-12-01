// =============================================================================
// L'enveloppe SOAP des messages SEFi.
//
// Tout ce qui est écrit ici est LU dans les contrats du package, jamais deviné :
//
//   * SOAP 1.2 — `<soap12:binding style="document" transport=".../soap/http"/>`
//     dans ServiceAccueilSEFiTransport_EXP_2.0.0.wsdl. L'espace de noms d'une
//     enveloppe SOAP 1.2 est http://www.w3.org/2003/05/soap-envelope, et le
//     type de contenu `application/soap+xml`, dont l'action est un paramètre.
//
//   * Quatre en-têtes, dans cet ordre — wsse:Security, ctxlps:ContexteLPS,
//     ctxbam:ContexteBAM, wsa:MessageID : ce sont les quatre `soap12:header`
//     déclarés pour chacune des deux opérations.
//
//   * Les actions — `urn:ServiceAccueilSEFiTransport:2.0.0:controlerRecevabilite`
//     et `…:valider`, recopiées des attributs `soapAction`.
//
// La structure des deux contextes vient des XSD : ROOT_ctxbam_CTXBAM_V01_02.xsd
// et ROOT_ctxlps_CTXLPS_V01_00.xsd. L'attribut `Version` y est `use="required"`,
// les autres champs sont `minOccurs="0"`.
// =============================================================================

import { document, element, optionnel, sequence, texte } from "./xml.ts";
import type { Assertions } from "./assertion.ts";

export const NS = {
  soap: "http://www.w3.org/2003/05/soap-envelope",
  wsa: "http://www.w3.org/2005/08/addressing",
  wsse: "http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd",
  ctxbam: "urn:siram:bam:ctxbam",
  ctxlps: "urn:siram:lps:ctxlps",
  soumis: "urn:ir:se_soumisfactransp",
  valide: "urn:ir:se_validefactransp",
} as const;

/** Les actions SOAP, recopiées des attributs `soapAction` du WSDL. */
export const ACTIONS = {
  controlerRecevabilite:
    "urn:ServiceAccueilSEFiTransport:2.0.0:controlerRecevabilite",
  valider: "urn:ServiceAccueilSEFiTransport:2.0.0:valider",
} as const;

export type ActionSefi = keyof typeof ACTIONS;

// ---------------------------------------------------------------------------
// ContexteLPS
// ---------------------------------------------------------------------------

export interface ContexteLps {
  /** `Id` — obligatoire dans le XSD. */
  readonly id: string;
  /** `Temps` — xsd:dateTime. */
  readonly temps: string;
  readonly emetteur?: string;
  readonly logiciel?: {
    /** `IDAM` et son attribut `R` : le référentiel de l'identifiant. */
    readonly idam?: string;
    readonly idamReferentiel?: string;
    readonly version?: string;
    readonly instance?: string;
    readonly nom?: string;
  };
  /** Attribut `Nature`. */
  readonly nature?: string;
  /** Attribut `Version`, `use="required"`. */
  readonly version: string;
}

export function contexteLps(ctx: ContexteLps): string {
  const logiciel = ctx.logiciel
    ? element(
        "ctxlps:LPS",
        {},
        sequence(
          ctx.logiciel.idam
            ? element("ctxlps:IDAM", { R: ctx.logiciel.idamReferentiel }, ctx.logiciel.idam)
            : "",
          optionnel("ctxlps:Version", ctx.logiciel.version),
          optionnel("ctxlps:Instance", ctx.logiciel.instance),
          optionnel("ctxlps:Nom", ctx.logiciel.nom),
        ),
      )
    : "";

  return element(
    "ctxlps:ContexteLPS",
    { "xmlns:ctxlps": NS.ctxlps, Nature: ctx.nature, Version: ctx.version },
    sequence(
      texte("ctxlps:Id", ctx.id),
      texte("ctxlps:Temps", ctx.temps),
      optionnel("ctxlps:Emetteur", ctx.emetteur),
      logiciel,
    ),
  );
}

// ---------------------------------------------------------------------------
// ContexteBAM
//
// SEL-MP-015 § 3.2 énumère, pour WS_FT2 et WS_FT3, exactement ce qu'il porte :
// COUVERTURE (GrandRegime, Organisme, CodeCentre), ASSURE (NIR de l'ouvrant
// droit et sa clé), BENEFICIAIRE (date de naissance et rang).
// ---------------------------------------------------------------------------

export interface ContexteBam {
  readonly id: string;
  readonly temps: string;
  readonly emetteur?: string;
  readonly dateReference?: string;
  readonly couverture: {
    readonly grandRegime?: string;
    readonly organisme?: string;
    readonly codeCentre?: string;
    readonly assure?: { readonly nir?: string; readonly cle?: string };
    readonly beneficiaire?: {
      readonly nir?: string;
      readonly cleNir?: string;
      readonly dateCertification?: string;
      readonly dateNaissance?: string;
      readonly rang?: number;
      readonly porteur?: string;
    };
  };
  readonly nature?: string;
  readonly version: string;
}

export function contexteBam(ctx: ContexteBam): string {
  const c = ctx.couverture;

  const assure = c.assure
    ? element(
        "ctxbam:ASSURE",
        {},
        element(
          "ctxbam:Id",
          {},
          sequence(optionnel("ctxbam:Num", c.assure.nir), optionnel("ctxbam:Cle", c.assure.cle)),
        ),
      )
    : "";

  const b = c.beneficiaire;
  const nirBeneficiaire = b?.nir
    ? element(
        "ctxbam:Nir",
        {},
        sequence(
          optionnel("ctxbam:Num", b.nir),
          optionnel("ctxbam:Cle", b.cleNir),
          optionnel("ctxbam:DateCertification", b.dateCertification),
        ),
      )
    : "";

  const beneficiaire = b
    ? element(
        "ctxbam:BENEFICIAIRE",
        {},
        sequence(
          nirBeneficiaire,
          optionnel("ctxbam:DateNai", b.dateNaissance),
          b.rang === undefined ? "" : texte("ctxbam:Rang", String(b.rang)),
          optionnel("ctxbam:Porteur", b.porteur),
        ),
      )
    : "";

  return element(
    "ctxbam:ContexteBAM",
    { "xmlns:ctxbam": NS.ctxbam, Nature: ctx.nature, Version: ctx.version },
    sequence(
      texte("ctxbam:Id", ctx.id),
      texte("ctxbam:Temps", ctx.temps),
      optionnel("ctxbam:Emetteur", ctx.emetteur),
      optionnel("ctxbam:DateRef", ctx.dateReference),
      element(
        "ctxbam:COUVERTURE",
        {},
        sequence(
          optionnel("ctxbam:GrandRegime", c.grandRegime),
          optionnel("ctxbam:Organisme", c.organisme),
          optionnel("ctxbam:CodeCentre", c.codeCentre),
          assure,
          beneficiaire,
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// L'enveloppe
// ---------------------------------------------------------------------------

export interface Enveloppe {
  readonly action: ActionSefi;
  readonly messageId: string;
  readonly assertions: Assertions;
  readonly contexteLps: ContexteLps;
  readonly contexteBam: ContexteBam;
  /** Le corps, déjà sérialisé : SE_SOUMISFACTRANSP ou SE_VALIDEFACTRANSP. */
  readonly corps: string;
}

/**
 * Monte l'enveloppe complète.
 *
 * `wsse:Security` reçoit les deux assertions telles que le fournisseur les a
 * rendues. Ce module ne les fabrique ni ne les signe : il ne saurait pas, et
 * il ne doit pas savoir.
 */
export function monterEnveloppe(e: Enveloppe): string {
  const securite = element(
    "wsse:Security",
    { "xmlns:wsse": NS.wsse },
    sequence(e.assertions.assertionPs, e.assertions.assertionLps),
  );

  const entete = element(
    "soap:Header",
    {},
    sequence(
      securite,
      contexteLps(e.contexteLps),
      contexteBam(e.contexteBam),
      element("wsa:MessageID", { "xmlns:wsa": NS.wsa }, e.messageId),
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
 * En SOAP 1.2 l'action n'est pas un en-tête HTTP mais un paramètre du type de
 * contenu — c'est la différence qui casse le plus souvent un premier appel.
 */
export function typeDeContenu(action: ActionSefi): string {
  return `application/soap+xml; charset=utf-8; action="${ACTIONS[action]}"`;
}
