// =============================================================================
// La couche d'authentification SEFi.
//
// POURQUOI ELLE EST VIDE, ET POURQUOI C'EST VOULU
//
// SEL-MP-015 § 3.1 : « le poste de travail doit disposer de composants
// permettant au progiciel d'accéder aux cartes à puces. Les composants d'accès
// liés à la carte CPx sont les librairies cryptographiques (CryptoLib) de
// l'ANS ». Et § 3.2 : « pour appeler les services de facturation en ligne, le
// progiciel doit obtenir les données CPx par lecture de la carte ».
//
// TSF est une application iOS adossée à un serveur. Il n'y a ni lecteur PC/SC,
// ni CryptoLib ANS, ni GALSS. Écrire ici une production d'assertion supposerait
// de savoir d'où vient la carte — et personne ne le sait avant que le GIE ait
// répondu à la question Q4.
//
// Ce module définit donc le PORT et rien d'autre. Un fournisseur d'assertion
// est injecté ; en son absence, tout appel est refusé, nommément. C'est
// exactement le parti retenu pour le certificat de chiffrement côté transport :
// un résolveur injecté, et un refus explicite plutôt qu'un repli silencieux.
// =============================================================================

/** Un refus de la couche SEFi, avec un code stable qu'on peut asserter. */
export class SefiRefus extends Error {
  readonly code: string;
  constructor(code: string, message: string) {
    super(message);
    this.name = "SefiRefus";
    this.code = code;
  }
}

/**
 * Les trois en-têtes que SEL-MP-015 § 3.2 déclare obligatoires pour WS_FT2 et
 * WS_FT3 : assertion PS, assertion LPS, contexte BAM.
 *
 * Chaque valeur est le fragment XML complet, prêt à entrer dans
 * `wsse:Security`. Ce module ne les fabrique pas : il les reçoit d'un
 * fournisseur qui, lui, aura accès à la carte.
 */
export interface Assertions {
  /** Assertion PS, niveau de contrôle 2. Porte `identifiantFacturation`. */
  readonly assertionPs: string;
  /** Assertion LPS. */
  readonly assertionLps: string;
}

/** Ce qu'il faut savoir pour demander une assertion. */
export interface DemandeAssertion {
  /**
   * Le numéro de facturation, clé comprise, à porter dans l'AttributeStatement.
   *
   * En utilisation multi-sociétés, SEL-MP-015 § 3.2 impose que ce soit celui de
   * la société MANDANTE — celle qui a réalisé le trajet — et non celui de la
   * mandataire dont la carte sert à s'authentifier. Le champ porte donc le PS
   * facturant de la FEL, EF_FTE52_01.
   */
  readonly identifiantFacturation: string;
  /** L'opération appelée, pour les services qui contrôlent le niveau. */
  readonly operation: string;
}

/**
 * Le port. Une implémentation devra lire la carte CPx ; il n'en existe aucune
 * dans ce dépôt, et il n'en existera pas avant la réponse du GIE.
 */
export interface FournisseurAssertion {
  obtenir(demande: DemandeAssertion): Promise<Assertions>;
}

/**
 * Le fournisseur par défaut : il refuse.
 *
 * Ce n'est pas un bouchon en attendant mieux, c'est le comportement correct.
 * Un fournisseur qui rendrait une assertion fabriquée localement produirait des
 * messages que le téléservice rejetterait, et le rejet arriverait bien plus
 * tard que ce refus-ci.
 */
export class AssertionIndisponible implements FournisseurAssertion {
  obtenir(demande: DemandeAssertion): Promise<Assertions> {
    return Promise.reject(
      new SefiRefus(
        "assertion_indisponible",
        `Aucun fournisseur d'assertion n'est raccordé : l'opération ${demande.operation} ` +
          "exige une assertion PS produite à partir de la carte CPx (SEL-MP-015 § 3.1). " +
          "Voir la question Q4 de supabase/QUESTIONS_GIE_SEFI.md.",
      ),
    );
  }
}

/**
 * Contrôle de compatibilité entre la spécialité du PS et l'autorisation du LPS.
 *
 * FACT-SFG-030 § 2.3 pose un tableau à deux lignes : un LPS « TX uniquement »
 * est INTERDIT pour la spécialité 55, et compatible avec la 56 ; un LPS « TS et
 * TX » est compatible avec les deux. C'est la seule règle d'authentification du
 * corpus qu'on puisse appliquer sans carte, alors on l'applique.
 */
export type AutorisationLps = "TX" | "TS_ET_TX";

export function specialiteCompatible(
  specialite: string,
  autorisation: AutorisationLps,
): boolean {
  if (autorisation === "TS_ET_TX") return specialite === "55" || specialite === "56";
  return specialite === "56";
}

export function exigerSpecialiteCompatible(
  specialite: string,
  autorisation: AutorisationLps,
): void {
  if (!specialiteCompatible(specialite, autorisation)) {
    throw new SefiRefus(
      "specialite_incompatible",
      `Un LPS autorisé « ${autorisation} » ne peut pas appeler les services en ligne ` +
        `pour la spécialité ${specialite} (FACT-SFG-030 § 2.3).`,
    );
  }
}
