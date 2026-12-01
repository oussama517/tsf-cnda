// =============================================================================
// L'analyse des retours : trois familles, aucune implémentation.
//
// CE QUE LES DOCUMENTS CNDA CONFIRMENT
//
// Volet technique § 1.3 : deux catégories de retours, et pour le périmètre
// Taxi, les RSP portent les références NOEMIE 531 (paiements) et 900 (rejets ou
// signalements). Trois familles, donc — et c'est tout ce qui est établi.
//
// CE QU'ILS NE DISENT PAS
//
// Aucun offset, aucune longueur, aucun code de prestation. L'ETS-DT-003, qui
// décrit le contenu des fichiers de retour, n'a pas été communiqué par le GIE.
//
// TODO_GIE_VALIDATION — tout ce fichier. Les trois parseurs sont DÉCLARÉS et
// non écrits. Chacun dit ce qui lui manque, et le motif finit dans
// `return_files.parse_error_message`, où il reste lisible : c'est ce qui
// évitera, dans six mois, de se demander pourquoi les retours ne sont pas
// décomposés.
//
// Le jour où l'ETS-DT-003 arrive, chaque `parse()` s'écrit, et rien d'autre ne
// bouge : ni la relève, ni le stockage brut, ni le rattachement, ni les statuts.
// =============================================================================

/** Les trois familles du périmètre Taxi, plus le cas où l'on ne sait pas. */
export type CategorieRetour =
  | "ServiceMessage"
  | "PaymentReturn531"
  | "RejectionReturn900"
  | "Unknown";

export interface ResultatAnalyse {
  readonly parsed: boolean;
  readonly errorCode: string;
  readonly errorMessage: string;
}

export interface ReturnParser {
  readonly categorie: CategorieRetour;
  /** Le document qui manque pour l'écrire. Vide quand il est écrit. */
  readonly documentManquant: string;
  /** Reconnaît-il ce contenu ? Un parseur qui doute répond non. */
  supports(rawContent: string): boolean;
  parse(rawContent: string): ResultatAnalyse;
}

/**
 * Socle commun : reconnaît sa famille, et refuse d'analyser.
 *
 * Il ne s'agit pas d'un bouchon provisoire qu'on oublierait de remplacer. Il
 * PRODUIT une information utile — la famille est reconnue, le brut est
 * conservé, le document manquant est nommé — qui est exactement ce que le
 * dossier de conformité demande tant que la documentation n'est pas là.
 */
abstract class ParseurNonEcrit implements ReturnParser {
  abstract readonly categorie: CategorieRetour;
  readonly documentManquant = "ETS-DT-003";
  protected abstract readonly manque: string;

  supports(): boolean {
    // L'aiguillage se fait sur la famille, déterminée en base par
    // `return_category()`. Un parseur ne devine pas sa propre pertinence à
    // partir d'un contenu dont il ignore la structure.
    return true;
  }

  parse(): ResultatAnalyse {
    return {
      parsed: false,
      errorCode: "SPEC_ABSENTE",
      errorMessage:
        `Famille ${this.categorie} reconnue, contenu conservé sans analyse. ` +
        `${this.manque} Le document ${this.documentManquant} n'a pas été communiqué : ` +
        `aucune position de champ n'est devinée.`,
    };
  }
}

export class ServiceMessageParser extends ParseurNonEcrit {
  readonly categorie = "ServiceMessage" as const;
  protected readonly manque =
    "Le volet technique § 1.3 énonce les CAUSES d'un rejet global — erreur de " +
    "chiffrement, virus, incohérence d'en-tête SMTP, contenu incorrect des types " +
    "000 et 999 — mais pas la structure du fichier qui les rapporte.";
}

export class PaymentReturn531Parser extends ParseurNonEcrit {
  readonly categorie = "PaymentReturn531" as const;
  protected readonly manque =
    "Référence NOEMIE 531, paiements des prestations liquidées. Ni les zones, " +
    "ni les codes de prestation, ni la façon de rattacher un paiement à une " +
    "ligne de facture ne sont documentés au dossier.";
}

export class RejectionReturn900Parser extends ParseurNonEcrit {
  readonly categorie = "RejectionReturn900" as const;
  protected readonly manque =
    "Référence NOEMIE 900. Le volet technique range REJETS et SIGNALEMENTS sous " +
    "cette même référence sans donner de quoi les distinguer : c'est le parseur " +
    "qui le fera, et non le classement.";
}

/**
 * Le registre, unique point d'aiguillage.
 *
 * Le jour où un parseur est écrit, il se substitue à son homologue ici, et
 * l'appelant ne change pas d'une ligne.
 */
export class RegistreParseurs {
  readonly #parseurs = new Map<CategorieRetour, ReturnParser>([
    ["ServiceMessage", new ServiceMessageParser()],
    ["PaymentReturn531", new PaymentReturn531Parser()],
    ["RejectionReturn900", new RejectionReturn900Parser()],
  ]);

  pour(categorie: CategorieRetour): ReturnParser | null {
    return this.#parseurs.get(categorie) ?? null;
  }

  analyser(categorie: CategorieRetour, rawContent: string): ResultatAnalyse {
    const parseur = this.pour(categorie);
    if (!parseur) {
      return {
        parsed: false,
        errorCode: "FAMILLE_INCONNUE",
        errorMessage:
          "Le retour n'appartient à aucune famille connue : ni message de service, " +
          "ni RSP 531 ou 900. Son contenu brut est conservé.",
      };
    }
    return parseur.parse(rawContent);
  }

  /** Ce qui manque, famille par famille. Sert l'écran de diagnostic. */
  etat(): Array<{ categorie: CategorieRetour; ecrit: boolean; documentManquant: string }> {
    return [...this.#parseurs.values()].map((p) => ({
      categorie: p.categorie,
      ecrit: false,
      documentManquant: p.documentManquant,
    }));
  }
}
