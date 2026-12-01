// =============================================================================
// Les données de PEC+, telles que SEL-MP-010 § 2.2 les décrit.
//
// Chaque champ porte sa référence DE_PEC_* ou DS_PEC_* : c'est par elle qu'on
// retrouve la règle qui le gouverne, et c'est elle qui nomme les colonnes du
// fichier de traces.
// =============================================================================

/** Un refus du module PEC+, avec un code stable qu'on peut asserter. */
export class PecRefus extends Error {
  readonly code: string;
  constructor(code: string, message: string) {
    super(message);
    this.name = "PecRefus";
    this.code = code;
  }
}

/** DE_PEC_007 — les quatre seules valeurs admises (RG_LPS_323). */
export const CODES_PRESTATION = ["ABA", "VSL", "ABA/VSL", "TXI"] as const;
export type CodePrestation = (typeof CODES_PRESTATION)[number];

/**
 * Les motifs du bloc CONTEXTETRANSPORT.
 *
 * SEL-MP-010 § 3.3.1 les donne littéralement : « valeur "AT" = DE_PEC_010,
 * valeur "ALD" = DE_PEC_011, valeur "CDP100" = DE_PEC_012, valeur "L115" =
 * DE_PEC_013 ». Ce sont des valeurs de la balise `Motif`, répétable.
 */
export const MOTIFS = {
  atmp: "AT",
  ald: "ALD",
  pec100: "CDP100",
  articleL115: "L115",
} as const;

/** Les données d'entrée du service. */
export interface DemandePec {
  /** DE_PEC_001 — NIR de l'assuré, différent de zéro. */
  readonly nirAssure: string;
  /** DE_PEC_002 — clé du NIR. */
  readonly cleNirAssure: string;
  /**
   * DE_PEC_003 — date de naissance du bénéficiaire, AAAA-MM-JJ.
   *
   * Peut être une « date lunaire » : le mois peut dépasser 12 et le jour peut
   * dépasser le dernier jour valide du mois. Aucun contrôle calendaire ne doit
   * donc être appliqué à cette date.
   */
  readonly dateNaissance: string;
  /** DE_PEC_004 — rang de naissance, numérique et différent de zéro. */
  readonly rangNaissance: number;
  /** DE_PEC_005 — date de prescription, AAAA-MM-JJ. */
  readonly datePrescription: string;
  /** DE_PEC_006 — date de réalisation de la prestation, AAAA-MM-JJ. */
  readonly dateRealisation: string;
  /** DE_PEC_007 */
  readonly codePrestation: CodePrestation;

  /** DE_PEC_010 — soins en rapport avec un AT/MP. */
  readonly soinsAtmp?: boolean;
  /** DE_PEC_011 — soins en rapport avec une ALD. */
  readonly soinsAld?: boolean;
  /** DE_PEC_012 — prise en charge à 100 %. */
  readonly priseEnCharge100?: boolean;
  /** DE_PEC_013 — soins en rapport avec l'article L115. */
  readonly articleL115?: boolean;

  /** DE_PEC_008 — date de l'AT/MP. */
  readonly dateAtmp?: string;
  /** DE_PEC_009 — identifiant de l'AT/MP. */
  readonly identifiantAtmp?: string;

  /** Code régime connu du bénéficiaire, porté par le contexte BAM. */
  readonly grandRegime?: string;
}

/** Une occurrence COUVERTURE de la réponse — AMO ou AMC. */
export interface Couverture {
  /** Identifiant du bloc CONTRATS, référencé par RMB/CONTRAT/@Id. */
  readonly id: string;
  /**
   * DS_PEC_124. Renseigné pour l'occurrence AMC, et exclusif des trois champs
   * de rattachement : « si l'IdOrg est renseigné, les 3 champs suivants ne le
   * sont pas ».
   */
  readonly idOrg: string | null;
  readonly grandRegime: string | null;   // DS_PEC_115
  readonly organisme: string | null;     // DS_PEC_116
  readonly entiteGestion: string | null; // DS_PEC_117
  readonly contrat: string | null;       // DS_PEC_123, occurrence AMC seulement
  readonly natureAssurance: string | null; // DS_PEC_118, occurrence AMO seulement
  /** DS_PEC_130 pour l'occurrence AMO, DS_PEC_131 pour l'AMC. */
  readonly cadreReglementContrats: string | null;
  /** DS_PEC_125, occurrence AMO seulement. */
  readonly cadreReglementContexte: string | null;
  /** DS_PEC_119, occurrence AMO seulement. */
  readonly dateMaternite: string | null;
  /** Vrai quand l'occurrence porte la part complémentaire. */
  readonly estAmc: boolean;
}

/** La réponse du service — SE_MODALITEPECB2TRANSP. */
export interface ReponsePec {
  readonly rangBeneficiaire: string | null;  // DS_PEC_120
  readonly situationParticuliere: string | null; // DS_PEC_122
  readonly couvertures: readonly Couverture[];
  readonly justificatifExoneration: string | null; // DS_PEC_126
  readonly taux: number | null;                    // DS_PEC_127
  /** Les libellés du bloc MESSAGE, à afficher tels quels. */
  readonly messages: readonly string[];
}

/**
 * La lecture « à plat » d'une réponse, dans les termes des références DS_PEC_*.
 *
 * C'est cette forme qui alimente le journal et le fichier de traces : l'arbre
 * XML est fidèle au message, cette vue-ci est fidèle au dictionnaire.
 */
export interface DonneesPec {
  readonly grandRegime: string;      // DS_PEC_115
  readonly caisse: string;           // DS_PEC_116
  readonly centre: string;           // DS_PEC_117
  readonly natureAssurance: string;  // DS_PEC_118
  readonly dateMaternite: string | null; // DS_PEC_119
  readonly rangBeneficiaire: string; // DS_PEC_120
  readonly situation: string;        // DS_PEC_122
  readonly typeContrat: string;      // DS_PEC_123
  readonly organismeComplementaire: string; // DS_PEC_124
  readonly destinataireReglement: string;   // DS_PEC_125
  readonly justificatifExoneration: string; // DS_PEC_126
  readonly taux: number | null;             // DS_PEC_127
  /** DS_PEC_130 — vrai pour « OUI ». */
  readonly tiersPayantAmo: boolean | null;
  /** DS_PEC_131 — vrai pour « OUI ». */
  readonly tiersPayantAmc: boolean | null;
  readonly messages: readonly string[];
}
