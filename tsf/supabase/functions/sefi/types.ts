// =============================================================================
// Le modèle d'une FEL, tel que SEL-MP-015 § 2.3.1 le décrit.
//
// Les noms français des champs portent leur référence d'entité fonctionnelle en
// commentaire : c'est ce qui permet de retrouver la règle qui les gouverne sans
// relire tout le corpus. Ce qui est marqué « O » dans le guide est obligatoire
// ici ; ce qui est marqué « F » est optionnel.
//
// CE QUI N'EST PAS ICI
//
// Les données que le DRAFT ne suffit pas à produire n'ont pas de champ : elles
// figureraient comme des cases à remplir alors que personne ne sait avec quoi.
// C'est le cas de la distance GPS et du niveau de certification (E63.22 à
// E63.24), qui n'existent qu'en tarification majorée dont les conditions
// vivent dans PDT-INF-818, absent du package.
// =============================================================================

/** Une somme en euros, telle que le format ND des guides l'attend. */
export type Montant = number;

/** FEL-PS Émetteur — E51. */
export interface Emetteur {
  readonly numero: string; // E51.01 — identifiant émetteur, paramétré
  readonly email: string;  // E51.02 — adresse mail de l'émetteur
}

/** FEL-PS facturant — E52. */
export interface PsFacturant {
  readonly numero: string;        // E52.01 — numéro AM du PS origine
  readonly raisonSociale: string; // E52.02
  readonly numeroCarte: string;   // E52.03 — numéro de la carte PS CPx
}

/** FEL-PS Prescripteur — E53. */
export interface Prescripteur {
  /**
   * E53.01. Le guide est formel : « à renseigner dans la FEL avec le numéro
   * FINESS si le numéro AM et le numéro FINESS du prescripteur sont présents
   * simultanément dans la PEL ».
   */
  readonly numero: string;
  readonly referentiel: "AM" | "FINESS";
  readonly codeSpecialite: string;          // E53.02
  readonly conditionExercice?: string;      // E53.03
  readonly rpps?: string;                   // E53.05
}

/** FEL-Prescription — E54. */
export interface Prescription {
  readonly numero?: string;              // E54.01
  readonly typePrescription: string;     // E54.02 — « Pel »
  readonly datePrescription: string;     // E54.03 — AAAA-MM-JJ
  readonly descriptifTransport?: string; // E54.04
  readonly justificatifPriseEnCharge: string; // E54.05
  readonly pec100Demandee?: boolean;     // E54.06
  readonly articleL115?: boolean;        // E54.07
}

/** FEL-Bénéficiaire — E55. */
export interface Beneficiaire {
  readonly nirAssure: string;      // E55.01
  readonly cleNirAssure: string;   // E55.02
  readonly dateNaissance: string;  // E55.03 — AAAA-MM-JJ
  readonly rang: number;           // E55.04
  readonly nomFamille: string;     // E55.05
  readonly nomUsage?: string;      // E55.06
  readonly prenom: string;         // E55.07
  readonly nirIndividuel?: string; // E55.08
  readonly cleNirIndividuel?: string; // E55.09
}

/** FEL-Couverture et FEL-Contrat — E56 et E57. */
export interface Couverture {
  readonly nature: string;          // E57.01
  readonly natureJustificatifOuvertureDroits: string; // E57.02
  readonly tiersPayant: string;     // E57.03 — cadre de règlement
  readonly grandRegime: string;     // E57.04
  readonly organisme: string;       // E57.05
  readonly entiteGestion: string;   // E57.06
  readonly dateMaternite?: string;  // E57.08
  readonly dateAtmp?: string;       // E57.09
  readonly numeroAtmp?: string;     // E57.10
  readonly accidentTiers?: boolean; // E57.11
  readonly dateAccidentTiers?: string; // E57.12
  readonly contrat: string;         // E56.01
  readonly numeroAdherent?: string; // E56.02
  readonly organismeComplementaire?: string; // E56.03
  readonly natureAssurance: string; // E56.04
}

/** FEL-Trajet — E63, et FEL-Exécution Trajet — E64. */
export interface Trajet {
  readonly identifiant: string;    // E62.01
  readonly naturePrestation: string; // E62.02
  readonly distanceParcourue: number; // E62.04
  readonly distanceFacturee: number;  // E62.12

  readonly dateDepart: string;     // E63.01 — AAAA-MM-JJ
  readonly heureDepart: string;    // E63.02 — hh:mm:ss, SANS décalage UTC
  readonly finessDepart?: string;  // E63.09
  readonly inseeDepart: string;    // E63.10
  readonly dateArrivee: string;    // E63.11
  readonly heureArrivee: string;   // E63.12
  readonly finessArrivee?: string; // E63.19
  readonly inseeArrivee: string;   // E63.20

  readonly nombreMalades: number;  // E63.21
  readonly allerRetourAVide: boolean; // E63.26
  readonly patientSeul: boolean;   // E63.27
  readonly refusTiersPayant?: boolean; // E62.10 — cadre du transport

  readonly vehicule: string;       // E64.01
  readonly nomConducteur: string;  // E64.02
  readonly prenomConducteur: string; // E64.03
  readonly departementAds: string; // E64.14
  readonly numeroAds: string;      // E64.15
  readonly codeCaisseAds: string;  // E64.16

  readonly montantPrestation: Montant; // E64.06
}

/** Le remboursement d'une prestation — E64.07 à E64.13. */
export interface Remboursement {
  readonly justificatifExoneration?: string; // E64.07
  readonly tauxRemboursement: number;        // E64.08 — 65, jamais 65.00
  readonly baseRemboursement: Montant;       // E64.09
  readonly montantAmo: Montant;              // E64.11
  readonly montantAmc: Montant;              // E64.12
  readonly resteACharge: Montant;            // E64.13
}

/** Les totaux — E50.11 à E50.14. */
export interface Totaux {
  readonly totalFacture: Montant;   // E50.11
  readonly totalAmo: Montant;       // E50.12
  readonly totalAmc: Montant;       // E50.13
  readonly resteACharge: Montant;   // E50.14
}

/** Une FEL en cours d'élaboration — DF_FTE_FEL. */
export interface Fel {
  readonly identifiant: string;   // E50.01 — attribué par le LPS, séquence continue
  readonly dateFacture: string;   // E50.02 — la date de la réponse de recevabilité
  readonly numeroLot?: string;    // E50.22 — attribué à la validation seulement
  readonly emetteur: Emetteur;
  readonly psFacturant: PsFacturant;
  readonly prescripteur: Prescripteur;
  readonly prescription: Prescription;
  readonly beneficiaire: Beneficiaire;
  readonly couverture: Couverture;
  readonly trajets: readonly Trajet[];
  readonly remboursement: Remboursement;
  readonly totaux: Totaux;
  /** E50.21 — rendu par WS_FT2, exigé par WS_FT3. */
  readonly certificat?: string;
  /** E50.20 — rendu par WS_FT2, à afficher au transporteur avant validation. */
  readonly clause?: string;
}

/** Un diagnostic rendu par le service — EF_FTE97. */
export interface Diagnostic {
  readonly code: string;
  readonly libelle: string;
  /** Renseigné quand le diagnostic porte sur un trajet et non sur la facture. */
  readonly trajet?: string;
}

/** La réponse de WS_FT2 — SE_ARCV_FACTRANSP. */
export interface ReponseRecevabilite {
  readonly clause: string | null;
  readonly certificat: string | null;
  readonly diagnostics: readonly Diagnostic[];
  /**
   * La règle de FACT-SFG-032 § 2.3.3 : « la FEL est recevable si et seulement
   * si les informations clause et certificat sont renseignées ».
   */
  readonly recevable: boolean;
}

/** L'accusé de réception rendu par WS_FT3 — EF_FTE70, SE_AVAL_FACTRANSP. */
export interface AccuseReception {
  readonly numeroFacture: string;      // E70.01
  readonly dateFacture: string;        // E70.02
  readonly numeroLot: string;          // E70.03
  readonly grandRegime: string | null; // E70.04
  readonly organisme: string | null;   // E70.05
  readonly entiteGestion: string | null; // E70.06
  readonly organismeDestinataire: string; // E70.07
  readonly dateTraitement: string | null;
  readonly diagnostics: readonly Diagnostic[];
}

/**
 * Les données d'un bénéficiaire que WS_BS2 ramènerait.
 *
 * La STRUCTURE seulement : le contrat de ce service n'est pas dans le package
 * (PDT-INF-934 p. 3 renvoie au « Package TLSi service transverse bénéficiaire »
 * sur l'espace Industriels). Ces champs sont ceux que FACT-SFG-032 RG_FTE202 et
 * FACT-SFG-035 RG_FTE586 énumèrent nommément — rien d'autre n'est supposé.
 */
export interface DonneesBeneficiaire {
  readonly codeRegime: string;       // EF_FTE22_01
  readonly codeCaisse: string;       // EF_FTE22_02
  readonly codeCentre: string;       // EF_FTE22_03
  readonly nomFamille: string;       // EF_FTE20_01
  readonly nomUsage: string;         // EF_FTE20_02
  readonly prenom: string;           // EF_FTE20_03
  readonly dateNaissance: string;    // EF_FTE20_04
  readonly rang: number;             // EF_FTE20_05
}

/**
 * Le contexte de prise en charge, WS_PEC1.
 *
 * FACT-SFG-032 RG_FTE203 et FACT-SFG-035 RG_FTE589 énumèrent exactement ces
 * champs comme étant ceux que le service ramène et que le transporteur doit
 * saisir lui-même quand il le désactive.
 */
export interface PriseEnCharge {
  readonly codeRegime: string;            // EF_FTE28_01
  readonly codeCaisse: string;            // EF_FTE28_02
  readonly codeCentre: string;            // EF_FTE28_03
  readonly natureAssurance: string;       // EF_FTE28_04
  readonly dateMaternite: string | null;  // EF_FTE28_05
  readonly rang: number;                  // EF_FTE28_06
  readonly contratAmoParticulier: string; // EF_FTE28_07
  readonly situationParticuliere: string; // EF_FTE28_08
  readonly tiersPayantReglementaire: string; // EF_FTE28_09
  readonly justificatifExoneration: string;  // EF_FTE29_02
  readonly taux: number;                     // EF_FTE29_03
}
