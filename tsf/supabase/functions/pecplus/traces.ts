// =============================================================================
// Le fichier de traces — SEL-MP-010 § 3.4.
//
// CE QUI EST NORMATIF ICI
//
//   * Le SÉPARATEUR : « un fichier au format CSV (séparateur ";") ».
//   * L'ORDRE des colonnes et leurs NOMS : « les pages suivantes décrivent
//     l'ordre et la nature des données à inscrire dans chaque enregistrement et
//     également les noms à utiliser pour nommer les en-têtes de colonne du
//     fichier (1er enregistrement) ».
//   * Le NOM du fichier :
//     PECTPIACS_traces_<nom>_<version>_<AAAAMMJJ>_<incrément>_<UUID>.csv
//   * L'ANONYMAT : « le NIR et la date de naissance seront remplacés par des X ».
//   * Le FORMAT des horodatages : AAAAMMJJhhmmssxxxxxx, « détailler au minimum à
//     la milliseconde et compléter avec des 0 si besoin », et « toutes les
//     données DateHeureRequetePEC doivent être de la même longueur ».
//   * Le SILENCE en cas d'échec : « le processus fonctionnel ne doit pas être
//     arrêté si l'enregistrement de la trace échoue ».
//
// POURQUOI IL N'Y A PAS DE COLONNE À ANONYMISER
//
// Le NIR et la date de naissance ne sont conservés NULLE PART par ce module :
// ni dans le journal, ni ici. L'anonymat n'est donc pas une transformation qu'on
// applique — et qu'on peut oublier d'appliquer —, c'est une propriété du
// schéma. Les deux constantes ci-dessous existent pour le cas où une colonne
// anonymisée serait un jour exigée.
// =============================================================================

export const SEPARATEUR = ";";

/** La valeur d'anonymat imposée par § 3.4 : « remplacés par des X ». */
export const ANONYME = "X";

/**
 * Les colonnes, dans l'ordre normatif, sous les noms de la colonne « Nom de
 * l'en-tête de la colonne » de SEL-MP-010 § 3.4.
 *
 * Le code de colonne — NAME_ID, MES_ID, … — est conservé en regard : il sert à
 * retrouver la ligne du guide, il n'entre pas dans le fichier.
 */
export const COLONNES: readonly { readonly code: string; readonly entete: string }[] = [
  { code: "NAME_ID", entete: "IdentUtilisateur" },
  { code: "MES_ID", entete: "MessageID" },
  { code: "DH_REQ", entete: "DateHeureRequetePEC" },
  { code: "DH_REP", entete: "DateHeureReponsePEC" },
  { code: "ID_DPEL", entete: "DE_PEC_005_DatePrescription" },
  { code: "ID_DPRE", entete: "DE_PEC_006_DatePrestation" },
  { code: "ID_CPRE", entete: "DE_PEC_007_CodePrestation" },
  { code: "ID_ATMP", entete: "DE_PEC_010_IndicATMP" },
  { code: "ID_ALD", entete: "DE_PEC_011_IndicALD" },
  { code: "ID_PEC100", entete: "DE_PEC_012_IndicPEC100" },
  { code: "ID_L115", entete: "DE_PEC_013_IndicL115" },
  { code: "ID_DATMP", entete: "DE_PEC_008_DateATMP" },
  { code: "ID_IATMP", entete: "DE_PEC_009_IdentATMP" },
  { code: "ID_CGR", entete: "DS_PEC_115_CodeGdRegime" },
  { code: "ID_NCaG", entete: "DS_PEC_116_NoCaisseGest" },
  { code: "ID_NCeG", entete: "DS_PEC_117_NoCentreGest" },
  { code: "ID_CNaA", entete: "DS_PEC_118_CodeNatAssurance" },
  { code: "ID_DMAT", entete: "DS_PEC_119_DateMaternite" },
  { code: "ID_RBEN", entete: "DS_PEC_120_RangBeneficiaire" },
  { code: "ID_ISP", entete: "DS_PEC_122_IndicSituationPart" },
  { code: "ID_TP", entete: "DS_PEC_123_TypeContrat" },
  { code: "ID_NoOC", entete: "DS_PEC_124_NoOrgCompl" },
  { code: "ID_DeRg", entete: "DS_PEC_125_DestReglt" },
  { code: "ID_EXO", entete: "DS_PEC_126_JustifExoTM" },
  { code: "ID_TPre", entete: "DS_PEC_127_TauxPrestation" },
  { code: "ID_ITPR1", entete: "DS_PEC_130_IndicTPReglt" },
  { code: "ID_ITPR2", entete: "DS_PEC_131_IndicTPReglt" },
  { code: "ID_COD", entete: "CodeErreurServicePEC" },
  { code: "ID_MERR", entete: "MotifErreurServicePEC" },
];

export const ENTETES: readonly string[] = COLONNES.map((c) => c.entete);

/**
 * Une valeur, échappée pour le CSV.
 *
 * Le séparateur est le point-virgule ; une valeur qui en contient un doit être
 * mise entre guillemets, sans quoi le fichier compte une colonne de plus. Les
 * libellés d'erreur du service en contiennent.
 */
export function champ(valeur: string | null | undefined): string {
  const v = valeur ?? "";
  if (v.includes(SEPARATEUR) || v.includes('"') || v.includes("\n") || v.includes("\r")) {
    return `"${v.replace(/"/g, '""')}"`;
  }
  return v;
}

/**
 * L'horodatage au format AAAAMMJJhhmmssxxxxxx.
 *
 * Les millisecondes de JavaScript sont complétées par trois zéros pour atteindre
 * les six chiffres de microsecondes : le guide demande « au minimum » la
 * milliseconde, et surtout une longueur constante.
 */
export function horodatage(instant: Date): string {
  const p = (n: number, l = 2) => String(n).padStart(l, "0");
  return (
    `${instant.getUTCFullYear()}${p(instant.getUTCMonth() + 1)}${p(instant.getUTCDate())}` +
    `${p(instant.getUTCHours())}${p(instant.getUTCMinutes())}${p(instant.getUTCSeconds())}` +
    `${p(instant.getUTCMilliseconds(), 3)}000`
  );
}

/** Une ligne du fichier, dans l'ordre des colonnes. */
export type LigneTrace = Readonly<Record<string, string | null | undefined>>;

export function ligne(valeurs: LigneTrace): string {
  return COLONNES.map((c) => champ(valeurs[c.entete])).join(SEPARATEUR);
}

/** Le fichier complet : en-têtes en premier enregistrement, puis les lignes. */
export function fichier(lignes: readonly LigneTrace[]): string {
  return [ENTETES.map(champ).join(SEPARATEUR), ...lignes.map(ligne)].join("\r\n");
}

/**
 * Le nom du fichier, au gabarit exact de § 3.4.
 *
 * L'exemple du guide :
 * PECTPIACS_traces_ADEMIS_V3_20141123_1_2404a520-e12b-3ad4-a710-64562a440120.csv
 */
export function nomFichier(params: {
  readonly nomLogiciel: string;
  readonly versionLogiciel: string;
  readonly creeLe: Date;
  readonly increment: number;
  readonly uuidInstance: string;
}): string {
  const p = (n: number) => String(n).padStart(2, "0");
  const d = params.creeLe;
  const date = `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}`;
  return (
    `PECTPIACS_traces_${params.nomLogiciel}_${params.versionLogiciel}_` +
    `${date}_${params.increment}_${params.uuidInstance}.csv`
  );
}

/**
 * L'objet du courriel d'envoi des traces, § 3.4.
 *
 * « [PECTPIACS] <nom éditeur> - Traces_période du <date début période> au
 * <date fin période> ». L'adresse destinataire figure dans le guide ; ce module
 * ne l'écrit pas en dur et n'envoie rien : l'envoi est une action humaine.
 */
export function objetCourriel(editeur: string, debut: Date, fin: Date): string {
  const p = (n: number) => String(n).padStart(2, "0");
  const j = (d: Date) => `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}`;
  return `[PECTPIACS] ${editeur} - Traces_période du ${j(debut)} au ${j(fin)}`;
}
