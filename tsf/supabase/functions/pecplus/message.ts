// =============================================================================
// La requête SE_ACQMODALITEPECB2TRANSP et la réponse SE_MODALITEPECB2TRANSP.
//
// L'ordre des balises suit les `xsd:sequence` de
// AUX_prescription_SE_ACQMODALITEPECB2TRANSP_V00_02.xsd :
//
//   Prescription : DatePrescription, PATIENT, EltTransport
//   Patient      : DateNai, RangNai, COUVERTURE
//   Couverture   : ASSURE
//   Assure       : Id { Num, Cle }
//   EltTransport : ModeTransport?, CONTEXTETRANSPORT
//   ContexteTransport : Motif*, IdentifiantAT?, DateATMP?, DateRealisation?
//
// Les dix exemples officiels confirment cette structure au caractère près, y
// compris le fait que COUVERTURE est imbriqué DANS PATIENT — ce que le tableau
// de SEL-MP-010 § 3.3.1, présenté à plat, ne laisse pas voir.
// =============================================================================

import { element, optionnel, sequence, texte } from "./xml.ts";
import { NS } from "./enveloppe.ts";
import { MOTIFS, PecRefus } from "./types.ts";
import type { Couverture, DemandePec, DonneesPec, ReponsePec } from "./types.ts";
import { lireDocument, tous, trouver, valeur } from "./xml.ts";

// --- Requête ----------------------------------------------------------------

/**
 * Les motifs, dans l'ordre où SEL-MP-010 § 3.3.1 les énumère.
 *
 * L'ordre est fixé ici plutôt que laissé au hasard des booléens : deux requêtes
 * identiques doivent produire deux messages identiques, sans quoi comparer une
 * requête à un exemple de référence ne veut plus rien dire.
 */
function motifs(d: DemandePec): string {
  const actifs: string[] = [];
  if (d.soinsAtmp) actifs.push(MOTIFS.atmp);
  if (d.soinsAld) actifs.push(MOTIFS.ald);
  if (d.priseEnCharge100) actifs.push(MOTIFS.pec100);
  if (d.articleL115) actifs.push(MOTIFS.articleL115);
  return actifs.map((m) => texte("p:Motif", m)).join("");
}

/** Le corps de l'opération `calculer`. */
export function construireRequete(d: DemandePec): string {
  if (!d.nirAssure || Number(d.nirAssure) === 0) {
    throw new PecRefus(
      "DE_PEC_001",
      "Le NIR de l'assuré est obligatoire et doit être différent de zéro.",
    );
  }
  if (!d.rangNaissance) {
    throw new PecRefus(
      "DE_PEC_004",
      "Le rang de naissance est obligatoire et doit être différent de zéro.",
    );
  }

  // « Lorsque l'indicateur soins en rapport avec AT/MP n'est pas positionné, la
  // date de l'AT/MP est nécessairement non renseignée », idem pour l'identifiant.
  if (!d.soinsAtmp && (d.dateAtmp || d.identifiantAtmp)) {
    throw new PecRefus(
      "DE_PEC_008",
      "Sans indicateur AT/MP, ni la date ni l'identifiant de l'AT/MP ne doivent être renseignés.",
    );
  }
  if (d.soinsAtmp && !d.dateAtmp && !d.identifiantAtmp) {
    throw new PecRefus(
      "DE_PEC_009",
      "En cas d'AT/MP, la date de l'AT/MP ou son identifiant doit être renseigné.",
    );
  }

  const patient = element(
    "p:PATIENT",
    {},
    sequence(
      texte("p:DateNai", d.dateNaissance),
      texte("p:RangNai", String(d.rangNaissance)),
      element(
        "p:COUVERTURE",
        {},
        element(
          "p:ASSURE",
          {},
          element(
            "p:Id",
            {},
            sequence(texte("p:Num", d.nirAssure), texte("p:Cle", d.cleNirAssure)),
          ),
        ),
      ),
    ),
  );

  const eltTransport = element(
    "p:EltTransport",
    {},
    sequence(
      texte("p:ModeTransport", d.codePrestation),
      element(
        "p:CONTEXTETRANSPORT",
        {},
        sequence(
          motifs(d),
          optionnel("p:IdentifiantAT", d.identifiantAtmp),
          optionnel("p:DateATMP", d.dateAtmp),
          texte("p:DateRealisation", d.dateRealisation),
        ),
      ),
    ),
  );

  return element(
    "req:SE_ACQMODALITEPECB2TRANSP",
    { "xmlns:req": NS.requete, "xmlns:p": NS.prescription },
    element(
      "p:PRESCRIPTION",
      {},
      sequence(texte("p:DatePrescription", d.datePrescription), patient, eltTransport),
    ),
  );
}

// --- Réponse ----------------------------------------------------------------

const OUI_NON = (v: string | null): boolean | null =>
  v === null ? null : v.toUpperCase() === "OUI";

/**
 * Lit SE_MODALITEPECB2TRANSP.
 *
 * La règle qui structure la lecture est celle de SEL-MP-010 § 3.3.2.2 :
 * « le champ IdOrg est exclusif des 3 champs GrandRegime, Organisme,
 * EntiteGestion. Si l'IdOrg est renseigné, les 3 champs suivants ne le sont
 * pas : il s'agit d'une couverture AMC. » C'est donc la présence d'IdOrg, et
 * elle seule, qui distingue les deux occurrences.
 */
export function lireReponse(xml: string): ReponsePec {
  const racine = lireDocument(xml);
  const corps = trouver(racine, "SE_MODALITEPECB2TRANSP");
  if (!corps) {
    throw new PecRefus(
      "reponse_illisible",
      "La réponse ne contient aucun SE_MODALITEPECB2TRANSP.",
    );
  }
  const facture = trouver(corps, "FACTURE");
  if (!facture) {
    throw new PecRefus("reponse_illisible", "La réponse ne contient aucune FACTURE.");
  }

  const couvertures: Couverture[] = tous(facture, "COUVERTURE").map((c) => {
    const idOrg = valeur(c, "IdOrg");
    const contrats = trouver(c, "CONTRATS");
    return {
      id: contrats?.attributs["Id"] ?? "",
      idOrg,
      grandRegime: valeur(c, "GrandRegime"),
      organisme: valeur(c, "Organisme"),
      entiteGestion: valeur(c, "EntiteGestion"),
      contrat: valeur(c, "CONTRATS/Contrat"),
      natureAssurance: valeur(c, "CONTRATS/NatureAssurance"),
      cadreReglementContrats: valeur(c, "CONTRATS/CadreReglement"),
      cadreReglementContexte: valeur(c, "CONTEXTE/CadreReglement"),
      dateMaternite: valeur(c, "CONTEXTE/DateMaternite"),
      estAmc: idOrg !== null && idOrg !== "",
    };
  });

  const rmb = trouver(facture, "RMB");
  const tauxBrut = rmb ? valeur(rmb, "Part/Tux") : null;

  return {
    rangBeneficiaire: valeur(facture, "BENEFICIAIRE/RangBen"),
    situationParticuliere: valeur(facture, "BENEFICIAIRE/SituationParticuliere"),
    couvertures,
    justificatifExoneration: rmb ? valeur(rmb, "Exo") : null,
    taux: tauxBrut === null || tauxBrut === "" ? null : Number(tauxBrut),
    messages: tous(facture, "MESSAGE").map((m) => valeur(m, "Libelle") ?? ""),
  };
}

/**
 * Met la réponse à plat, dans les termes du dictionnaire DS_PEC_*.
 *
 * C'est cette forme qui alimente le journal et le fichier de traces. Elle ne
 * remplace pas `lireReponse` : l'arbre reste disponible pour l'affichage exigé
 * par RG_LPS_350, qui demande les données « telles que retournées par le
 * service ».
 */
export function aplatir(reponse: ReponsePec): DonneesPec {
  const amo = reponse.couvertures.find((c) => !c.estAmc) ?? null;
  const amc = reponse.couvertures.find((c) => c.estAmc) ?? null;

  // ---------------------------------------------------------------------
  // DS_PEC_125 — le guide et l'exemple officiel se contredisent.
  //
  // SEL-MP-010 § 3.3.2.2 écrit : « le champ cadreReglement du bloc CONTEXTE
  // est renseigné uniquement dans l'occurrence COUVERTURE AMO ».
  //
  // L'exemple officiel WS_PEC+_CMU-C_Response.xml fait l'inverse : le CONTEXTE
  // de l'occurrence AMO est VIDE (`<CONTEXTE/>`), et c'est le CONTEXTE de
  // l'occurrence AMC qui porte `<CadreReglement>15</CadreReglement>`.
  //
  // On lit donc la valeur là où elle se trouve, sans présumer de l'occurrence :
  // elle est unique dans le message, et c'est le destinataire de règlement de
  // LA FACTURE, pas d'une couverture. Retenir l'AMO seule, comme le texte le
  // dit, laisserait la donnée vide sur exactement les cas — CMU-C, AME, ACS —
  // où elle a un sens.
  //
  // L'écart est signalé au GIE : voir supabase/QUESTIONS_GIE_PECPLUS.md.
  // ---------------------------------------------------------------------
  const destinataireReglement =
    reponse.couvertures
      .map((c) => c.cadreReglementContexte)
      .find((v) => v !== null && v !== "") ?? "";

  return {
    grandRegime: amo?.grandRegime ?? "",
    caisse: amo?.organisme ?? "",
    centre: amo?.entiteGestion ?? "",
    natureAssurance: amo?.natureAssurance ?? "",
    dateMaternite: amo?.dateMaternite ?? null,
    rangBeneficiaire: reponse.rangBeneficiaire ?? "",
    situation: reponse.situationParticuliere ?? "",
    typeContrat: amc?.contrat ?? "",
    organismeComplementaire: amc?.idOrg ?? "",
    destinataireReglement,
    justificatifExoneration: reponse.justificatifExoneration ?? "",
    taux: reponse.taux,
    tiersPayantAmo: OUI_NON(amo?.cadreReglementContrats ?? null),
    tiersPayantAmc: OUI_NON(amc?.cadreReglementContrats ?? null),
    messages: reponse.messages,
  };
}

/**
 * Le centre gestionnaire cadré pour le flux B2.
 *
 * FACT-SFG-037 RG_LPS_343, précision (1) : « dans le cas où la donnée "centre
 * gestionnaire" restituée par le service PEC+ est d'une longueur inférieure à 4
 * caractères, il convient de renseigner le flux B2 en cadrant cette donnée à
 * droite et en la complétant par des zéros à gauche ».
 *
 * Cette fonction CALCULE la valeur ; elle ne l'écrit nulle part. Le
 * raccordement au sérialiseur B2 touche une chaîne gelée.
 */
export function centreGestionnairePourB2(centre: string): string {
  if (centre === "") return "";
  return centre.padStart(4, "0");
}
