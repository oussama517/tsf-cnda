// =============================================================================
// La couche SCOR — pièces justificatives.
//
// POURQUOI ELLE S'ARRÊTE OÙ ELLE S'ARRÊTE
//
// FACT-SFG-033 § 1.4 annonce : « seuls les documents suivants sont fournis aux
// éditeurs : FTE03 (des SFG FTE), PG (des SFG SCOR), TT-TA (des SFG SCOR), DICO
// (des SFG SCOR) ». Le package n'en contient qu'un, FTE03. Or FTE03 se borne à
// dire que TT01 à TT04 sont « identiques » aux fonctionnalités SCOR — sans les
// décrire.
//
// Le format du fichier d'index SCANORDO, la structure du dossier et du lot de
// justificatifs, et le message SEH sont donc hors de portée. Ce module pose ce
// que FACT-SFG-033 § 2.4.1.1 spécifie entièrement — les données à conserver — et
// REFUSE nommément tout ce qui demanderait de deviner un format.
//
// DEUX EXCLUSIONS EXPLICITES DU CORPUS, RESPECTÉES ICI
//
//   * « La procédure de gravure sur CDROM ne s'applique pas pour les
//     Transporteurs. En conséquence, la fonctionnalité TT05 ne doit pas être
//     implémentée. »
//   * « Le processus de diffusion des lots de PJ vers un OCT ne doit pas être
//     implémenté par les éditeurs Transporteurs. »
// =============================================================================

import { SefiRefus } from "./assertion.ts";

/** Les onze natures de pièce justificative, FACT-SFG-033 § 2.3. */
export const NATURES_PJ = {
  PRST: "Prescription de transport",
  DAPA: "Demande d'accord préalable, volet 3",
  ANST: "Attestation de service fait, signature manuscrite",
  ASF: "Attestation de service fait, signature numérique",
  FSNC: "Facture papier S3601",
  XFAM: "Formulaire 606b, signature manuscrite",
  XAAM: "Formulaire 606b annexe, signature manuscrite",
  XFAN: "Formulaire 606b, signature numérique",
  XAAN: "Formulaire 606b annexe, signature numérique",
  FRST: "Attestation de frais de transport, péages compris",
  AUTP: "Autre pièce justificative réglementaire",
} as const;

export type NaturePj = keyof typeof NATURES_PJ;

/** `FSNC` n'existe que pour une facture B2 : elle EST la facture papier. */
const RESERVEES_B2: readonly NaturePj[] = ["FSNC"];

export function natureAdmise(nature: NaturePj, voie: "fel" | "b2"): boolean {
  if (voie === "fel") return !RESERVEES_B2.includes(nature);
  return true;
}

/** Le type de lot SCOR : 1 pour un lot de FEL, 2 pour un lot B2. */
export function typeLotScor(voie: "fel" | "b2"): "1" | "2" {
  return voie === "fel" ? "1" : "2";
}

/**
 * Les données de niveau lot — EF_FTE84.
 *
 * FACT-SFG-033 § 2.4.1.1 les fait venir, pour une facture B2, de positions
 * précises du fichier : n° de lot en type 1 positions 20-22, date de création
 * en type 1 positions 72-77, nombre de factures en type 6 positions 11-13, nom
 * commercial de l'émetteur en type 1 positions 30-69.
 *
 * Ce module NE LIT PAS le fichier B2. Il reçoit ces valeurs déjà extraites, par
 * les fonctions du moteur B2 qui les connaissent — c'est ce qui garantit qu'on
 * ne duplique pas la mise en forme B2 dans la voie SEFi.
 */
export interface LotPj {
  readonly numeroLot: string;      // EF_FTE84_01
  readonly dateCreation: string;   // EF_FTE84_02 — AAAA-MM-JJ
  readonly nombreFactures: number; // EF_FTE84_03
  readonly nomEmetteur: string;    // EF_FTE84_04
  readonly voie: "fel" | "b2";
}

/** Les données de niveau facture — EF_FTE85. */
export interface FacturePj {
  readonly numeroFacture: string;        // EF_FTE85_01
  readonly crl: string;                  // EF_FTE85_02
  readonly numeroPs: string;             // EF_FTE85_03
  readonly grandRegime: string;          // EF_FTE85_04
  readonly caisse: string;               // EF_FTE85_05
  readonly centre: string;               // EF_FTE85_06
  readonly modeSecurisation: string;     // EF_FTE85_07
  readonly codeRenouvellement: string;   // EF_FTE85_08
  readonly totalFacture: number;         // EF_FTE85_09
  readonly totalRemboursable: number;    // EF_FTE85_10
  readonly nirAssure: string;            // EF_FTE85_11
  readonly dateNaissance: string;        // EF_FTE85_12
  readonly rang: number;                 // EF_FTE85_13
  readonly nirBeneficiaire: string;      // EF_FTE85_14
  readonly typeFe: "fel" | "b2";         // EF_FTE85_15
  readonly organismeDestinataire: string; // EF_FTE85_16
  readonly rpps: string;                 // EF_FTE85_17
  readonly codeSpecialite: string;       // EF_FTE85_18
}

/**
 * Une pièce justificative peut-elle être transmise par son seul identifiant ?
 *
 * FACT-SFG-033 § 2.4.1.2 : « il n'est pas possible de transmettre l'identifiant
 * d'une PJ si cet identifiant n'a pas été transmis au moins une fois pour une
 * FEL pour laquelle un accusé de réception a été délivré par l'AMO ». Et :
 * « une facture électronique au format B2 ne reçoit pas d'accusé de réception
 * de la part de l'AMO. Ce qui implique que si l'identifiant d'une PJ n'a pas
 * été transmis au préalable au moins une fois pour une PJ d'une FEL, cet
 * identifiant ne peut être transmis. La PJ numérique devra à nouveau être
 * créée. »
 *
 * C'est une règle complète et sans ambiguïté : elle s'applique.
 */
export function identifiantReutilisable(historique: {
  readonly transmisPourFel: boolean;
  readonly accuseReceptionRecu: boolean;
  readonly arlPositifSurDossierInitial: boolean;
}): boolean {
  return (
    historique.transmisPourFel &&
    historique.accuseReceptionRecu &&
    historique.arlPositifSurDossierInitial
  );
}

/**
 * L'horodatage du lot SCOR — FACT-SFG-033 § 2.4.1.3.
 *
 * « Le progiciel doit renseigner ce champ suivant le format suivant :
 * AAAA-MM-JJT00:00:00 » — l'heure est littéralement à zéro, ce n'est pas un
 * gabarit à remplir.
 */
export function horodatageLot(dateElaboration: string): string {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dateElaboration)) {
    throw new Error(`Date d'élaboration illisible : ${dateElaboration}`);
  }
  return `${dateElaboration}T00:00:00`;
}

// ---------------------------------------------------------------------------
// Ce qui refuse
// ---------------------------------------------------------------------------

const MOTIF_ABSENT =
  "Les SFG SCOR (PG, TT-TA, DICO) annoncées par FACT-SFG-033 § 1.4 comme fournies " +
  "aux éditeurs ne sont pas dans le package SEFi Taxi DRAFT. Le format n'est donc " +
  "pas connu, et il ne sera pas deviné. Voir la question Q1 de " +
  "supabase/QUESTIONS_GIE_SEFI.md.";

/** Le fichier d'index SCANORDO — F_SCOR02. Format inconnu. */
export function construireScanordo(): never {
  throw new SefiRefus("sfg_scor_absentes", `Fichier d'index SCANORDO : ${MOTIF_ABSENT}`);
}

/** L'en-tête SEH du lot de justificatifs — F_SCOR06. Format inconnu. */
export function construireEnteteSeh(): never {
  throw new SefiRefus("sfg_scor_absentes", `En-tête SEH : ${MOTIF_ABSENT}`);
}

/** Le message SMTP du lot — F_SCOR05, fonctionnalité TT04. Format inconnu. */
export function construireMessageScor(): never {
  throw new SefiRefus("sfg_scor_absentes", `Message SMTP SCOR : ${MOTIF_ABSENT}`);
}

/** TT05, gravure sur CD-ROM. Explicitement hors périmètre transporteur. */
export function graverCdrom(): never {
  throw new SefiRefus(
    "tt05_hors_perimetre",
    "FACT-SFG-033 § 1.4 : « la procédure de gravure sur CDROM ne s'applique pas pour " +
      "les Transporteurs. En conséquence, la fonctionnalité TT05 ne doit pas être " +
      "implémentée par les éditeurs de LPS Transporteurs. »",
  );
}

/** Diffusion des lots de PJ vers un OCT. Explicitement hors périmètre. */
export function diffuserVersOct(): never {
  throw new SefiRefus(
    "oct_hors_perimetre",
    "FACT-SFG-033 § 1.4 : « le processus de diffusion des lots de PJ vers un OCT " +
      "ne doit pas être implémenté par les éditeurs Transporteurs. »",
  );
}
