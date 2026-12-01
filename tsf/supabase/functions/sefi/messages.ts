// =============================================================================
// Les messages de WS_FT2 et WS_FT3, écrits d'après les XSD du package.
//
// L'ORDRE DES BALISES N'EST PAS UN DÉTAIL
//
// Les types du package sont des `xsd:sequence` : l'ordre y est normatif. Une
// balise à la bonne place mais au mauvais rang fait échouer la validation du
// schéma côté serveur, et le message d'erreur qui revient ne dit pas laquelle.
// L'ordre employé ici est recopié des complexTypes, dans cet ordre exact :
//
//   Facture_SE_SOUMISFACTRANSP : TOTFAC, EMETTEUR, ORIGINE, BENEFICIAIRE,
//     PREALABLE?, COUVERTURE (1..2), CADRE
//   Facture_SE_VALIDEFACTRANSP : Numero, DateFacturation, TOTFAC, CLAUSE,
//     EMETTEUR, ORIGINE, BENEFICIAIRE, PREALABLE?, COUVERTURE (1..2), CADRE,
//     ENVELOPPE
//
// CE QUI N'EST PAS ÉMIS
//
//   * `DistanceGPS`, `DistanceReferentiel`, `NiveauCertification` : ces balises
//     existent dans le XSD mais SEL-MP-015 § 2.3.1 les conditionne à la
//     tarification majorée, dont les conditions vivent dans PDT-INF-818, absent
//     du package. Les émettre au jugé serait inventer une donnée que le guide
//     interdit explicitement de modifier à la main.
//   * `SomNR`, `TotMajTrjCourt`, `TotSupplement` : SEL-MP-015 § 3.4.1 les
//     marque « balise non utilisée ».
// =============================================================================

import { element, optionnel, sequence, texte } from "./xml.ts";
import { NS } from "./enveloppe.ts";
import type { Diagnostic, Fel, Montant, Trajet } from "./types.ts";
import type { AccuseReception, ReponseRecevabilite } from "./types.ts";
import { lireDocument, tous, trouver, valeur } from "./xml.ts";

// --- Formats ----------------------------------------------------------------

/** Un montant au format ND : point décimal, deux décimales. */
export function montant(valeur: Montant): string {
  return valeur.toFixed(2);
}

/**
 * Un taux, sans décimale non significative.
 *
 * PDT-INF-293 v3.04, repris dans SEL-MP-015 § 3 : « le taux de remboursement
 * est valorisé avec 65 et non avec 65.00 ».
 */
export function taux(valeur: number): string {
  return String(Number(valeur.toFixed(2)));
}

/**
 * Une heure locale, sans décalage UTC.
 *
 * PDT-INF-293 v3.04 : « il est demandé de ne pas indiquer le décalage par
 * rapport à l'heure UTC. Par exemple, pour une heure locale de 15h27, indiquer
 * dans le flux "15:27:00" au lieu de "15:27:00+2:00" ».
 */
export function heure(valeur: string): string {
  const m = valeur.match(/^(\d{2}):(\d{2})(?::(\d{2}))?/);
  if (!m) throw new Error(`Heure illisible : ${valeur}`);
  return `${m[1]}:${m[2]}:${m[3] ?? "00"}`;
}

const bool = (v: boolean) => (v ? "true" : "false");

// --- Construction -----------------------------------------------------------

function totfac(fel: Fel): string {
  return element(
    "TOTFAC",
    {},
    sequence(
      texte("TotFac", montant(fel.totaux.totalFacture)),
      texte("TotPECAMO", montant(fel.totaux.totalAmo)),
      texte("TotPECAMC", montant(fel.totaux.totalAmc)),
      texte("TotRAC", montant(fel.totaux.resteACharge)),
    ),
  );
}

function emetteur(fel: Fel): string {
  return element(
    "EMETTEUR",
    {},
    sequence(
      texte("Numero", fel.emetteur.numero),
      texte("Email", fel.emetteur.email),
    ),
  );
}

function origine(fel: Fel): string {
  return element(
    "ORIGINE",
    {},
    sequence(
      texte("Numero", fel.psFacturant.numero),
      texte("RaisonSociale", fel.psFacturant.raisonSociale),
      texte("NumCarte", fel.psFacturant.numeroCarte),
    ),
  );
}

function beneficiaire(fel: Fel): string {
  const b = fel.beneficiaire;
  const nir = b.nirIndividuel
    ? element(
        "Nir",
        {},
        sequence(optionnel("Num", b.nirIndividuel), optionnel("Cle", b.cleNirIndividuel)),
      )
    : "";
  return element(
    "BENEFICIAIRE",
    {},
    sequence(
      nir,
      texte("NomFamille", b.nomFamille),
      optionnel("NomUsage", b.nomUsage),
      texte("Prenom", b.prenom),
      texte("DateNai", b.dateNaissance),
      texte("Rang", String(b.rang)),
    ),
  );
}

function couverture(fel: Fel): string {
  const c = fel.couverture;
  const assure = element(
    "ASSURE",
    {},
    element(
      "Id",
      {},
      sequence(texte("Num", c.grandRegime ? fel.beneficiaire.nirAssure : ""), texte("Cle", fel.beneficiaire.cleNirAssure)),
    ),
  );

  const contexte = element(
    "CONTEXTE",
    {},
    sequence(
      texte("NatureJOD", c.natureJustificatifOuvertureDroits),
      texte("CadreReglement", c.tiersPayant),
      optionnel("DateMaternite", c.dateMaternite),
      c.dateAtmp
        ? element(
            "ATMP",
            {},
            sequence(texte("DateATMP", c.dateAtmp), optionnel("NumATMP", c.numeroAtmp)),
          )
        : "",
      c.accidentTiers
        ? element(
            "ACCIDENT",
            {},
            sequence(
              texte("IndAccident", bool(true)),
              optionnel("dateAccident", c.dateAccidentTiers),
            ),
          )
        : "",
    ),
  );

  return element(
    "COUVERTURE",
    {},
    sequence(
      optionnel("IdOrg", c.organismeComplementaire),
      texte("GrandRegime", c.grandRegime),
      texte("Organisme", c.organisme),
      texte("EntiteGestion", c.entiteGestion),
      texte("Nature", c.nature),
      assure,
      element(
        "CONTRATS",
        {},
        sequence(texte("Contrat", c.contrat), texte("NatureAssurance", c.natureAssurance)),
      ),
      contexte,
    ),
  );
}

function adresse(insee: string): string {
  // `Dis`, `Cod`, `Cmn` et `CodeCommune` sont les seuls non optionnels du type
  // Adresse. Nous ne connaissons de façon fiable que le code commune INSEE :
  // les trois autres reçoivent la même valeur plutôt qu'une invention, et le
  // libellé de commune reste vide côté SEFi tant que le corpus n'exige pas de
  // le peupler depuis un référentiel que nous n'avons pas.
  return element(
    "Adresse",
    {},
    sequence(
      texte("Dis", ""),
      texte("Cod", insee.slice(0, 5)),
      texte("Cmn", ""),
      texte("CodeCommune", insee),
    ),
  );
}

function lieuTemps(
  balise: "DEPART" | "ARRIVEE",
  date: string,
  h: string,
  insee: string,
  finess?: string,
): string {
  return element(
    balise,
    {},
    sequence(
      texte("Date", date),
      texte("Heure", heure(h)),
      adresse(insee),
      optionnel("CodeFINESS", finess),
    ),
  );
}

function trajet(t: Trajet): string {
  return element(
    "TRJ",
    {},
    sequence(
      texte("Identifiant", t.identifiant),
      lieuTemps("DEPART", t.dateDepart, t.heureDepart, t.inseeDepart, t.finessDepart),
      lieuTemps("ARRIVEE", t.dateArrivee, t.heureArrivee, t.inseeArrivee, t.finessArrivee),
      texte("Vehicule", t.vehicule),
      texte("NomConducteur", t.nomConducteur),
      texte("PrenomConducteur", t.prenomConducteur),
      texte("DistanceParcourue", String(t.distanceParcourue)),
      texte("NbPersonnesTransportees", String(t.nombreMalades)),
      optionnel("NumeroAutorisation", t.numeroAds),
      t.refusTiersPayant === undefined ? "" : texte("RefusTP", bool(t.refusTiersPayant)),
      element(
        "ADS",
        {},
        sequence(
          optionnel("NumeroADS", t.numeroAds),
          optionnel("CodeCPAMADS", t.codeCaisseAds),
          optionnel("DepartementADS", t.departementAds),
        ),
      ),
      texte("IndicateurARVide", bool(t.allerRetourAVide)),
      texte("PatientSeulSurXkms", bool(t.patientSeul)),
    ),
  );
}

function service(fel: Fel): string {
  const r = fel.remboursement;
  const rmb = element(
    "RMB",
    {},
    sequence(
      optionnel("Exo", r.justificatifExoneration),
      element(
        "Part",
        {},
        sequence(
          texte("Tux", taux(r.tauxRemboursement)),
          texte("Mnt", montant(r.montantAmo)),
          texte("Bas", montant(r.baseRemboursement)),
        ),
      ),
      element("CONTRAT", {}, texte("Contrat", fel.couverture.contrat)),
    ),
  );

  const rac = element("RAC", {}, element("Part", {}, texte("Mnt", montant(r.resteACharge))));

  const detail = fel.trajets
    .map((t) =>
      element(
        "TRSP",
        {},
        sequence(
          // Un EFT au minimum : le XSD impose `maxOccurs="unbounded"` sans
          // minimum nul. La ventilation détaillée par type de forfait, tarif
          // kilométrique et majoration reste à écrire, faute d'une table des
          // valeurs de `TypFac` dans le package.
          element(
            "EFT",
            {},
            sequence(
              texte("TypFac", "T"),
              texte("Qte", String(t.distanceFacturee)),
              texte("Mnt", montant(t.montantPrestation)),
            ),
          ),
          trajet(t),
        ),
      ),
    )
    .join("");

  return element(
    "SERVICE",
    {},
    sequence(
      texte("Prs", fel.trajets[0]?.naturePrestation ?? ""),
      rmb,
      rac,
      element("TOTTRJ", {}, texte("TotPrest", montant(fel.totaux.totalFacture))),
      detail,
    ),
  );
}

function partenaire(balise: string, numero: string, referentiel: string, spe?: string, rpps?: string, conditionExercice?: string): string {
  const prestataire =
    rpps || conditionExercice
      ? element(
          "PRESTATAIRE",
          {},
          sequence(
            rpps ? element("Numero", { R: "RPPS" }, rpps) : "",
            optionnel("ConditionExercice", conditionExercice),
          ),
        )
      : "";
  return element(
    balise,
    {},
    sequence(
      element("Numero", { R: referentiel }, numero),
      optionnel("CodeSpe", spe),
      prestataire,
    ),
  );
}

function cadre(fel: Fel): string {
  const p = fel.prescription;
  const pr = fel.prescripteur;

  const prescription = element(
    "PRESCRIPTION",
    {},
    sequence(
      optionnel("Numero", p.numero),
      texte("Date", p.datePrescription),
      texte("JustPecPres", p.justificatifPriseEnCharge),
      texte("Pec100Demande", bool(p.pec100Demandee ?? false)),
      partenaire(
        "PRESCRIPTEUR",
        pr.numero,
        pr.referentiel,
        pr.codeSpecialite,
        pr.rpps,
        pr.conditionExercice,
      ),
      texte("Pel", p.typePrescription),
      texte("ArtL115", bool(p.articleL115 ?? false)),
    ),
  );

  return element(
    "CADRE",
    {},
    sequence(
      p.descriptifTransport
        ? element("TRANSPORT", {}, texte("Descriptif", p.descriptifTransport))
        : "",
      element(
        "EXECUTION",
        {},
        sequence(
          prescription,
          partenaire("EXECUTANT", fel.psFacturant.numero, "AM"),
          service(fel),
        ),
      ),
    ),
  );
}

/** Le corps de WS_FT2 — `SE_SOUMISFACTRANSP`. */
export function soumettre(fel: Fel): string {
  return element(
    "sm:SE_SOUMISFACTRANSP",
    { "xmlns:sm": NS.soumis },
    element(
      "FACTURE",
      {},
      sequence(totfac(fel), emetteur(fel), origine(fel), beneficiaire(fel), couverture(fel), cadre(fel)),
    ),
  );
}

/**
 * Le corps de WS_FT3 — `SE_VALIDEFACTRANSP`.
 *
 * Il exige la clause et le certificat rendus par WS_FT2, ainsi que le numéro de
 * facture et le numéro de lot que le LPS attribue à ce moment-là seulement
 * (FACT-SFG-032 § 2.3.4).
 */
export function valider(fel: Fel): string {
  if (!fel.certificat || !fel.clause) {
    throw new Error(
      "Une FEL ne se valide qu'avec la clause et le certificat rendus par WS_FT2 " +
        "(FACT-SFG-032 § 2.3.3 : « la FEL est recevable si et seulement si les " +
        "informations clause et certificat sont renseignées »).",
    );
  }
  if (!fel.numeroLot) {
    throw new Error("Le numéro de lot est attribué avant la validation (RG_FTE287).");
  }

  return element(
    "vd:SE_VALIDEFACTRANSP",
    { "xmlns:vd": NS.valide },
    sequence(
      element(
        "FACTURE",
        {},
        sequence(
          texte("Numero", fel.identifiant),
          texte("DateFacturation", fel.dateFacture),
          totfac(fel),
          element("CLAUSE", {}, texte("Texte", fel.clause)),
          emetteur(fel),
          origine(fel),
          beneficiaire(fel),
          couverture(fel),
          cadre(fel),
          element("ENVELOPPE", {}, texte("Lot", fel.numeroLot)),
        ),
      ),
      element("CERTIFICAT", {}, texte("Valeur", fel.certificat)),
    ),
  );
}

// --- Lecture des réponses ---------------------------------------------------

function diagnostics(racine: { enfants: unknown[] } | null, chemin: string): Diagnostic[] {
  if (!racine) return [];
  return tous(racine as never, chemin).map((d) => ({
    code: valeur(d, "Code") ?? "",
    libelle: valeur(d, "Libelle") ?? "",
  }));
}

/**
 * Lit la réponse de WS_FT2 — `SE_ARCV_FACTRANSP`.
 *
 * La règle de recevabilité est celle de FACT-SFG-032 § 2.3.3, à la lettre : la
 * FEL est recevable SI ET SEULEMENT SI la clause ET le certificat sont
 * renseignés. Un diagnostic n'y change rien par lui-même — les diagnostics sont
 * à afficher, pas à interpréter.
 */
export function lireRecevabilite(xml: string): ReponseRecevabilite {
  const racine = lireDocument(xml);
  const reponse = trouver(racine, "SE_ARCV_FACTRANSP");
  if (!reponse) {
    throw new Error("Réponse WS_FT2 illisible : aucun SE_ARCV_FACTRANSP.");
  }

  const facture = trouver(reponse, "FACTURE");
  const clause = facture ? valeur(facture, "CLAUSE/Texte") : null;
  const certificat = facture ? valeur(facture, "CERTIFICAT/Valeur") : null;

  const parFacture = diagnostics(facture, "DIAGNOSTIC");
  const parTrajet: Diagnostic[] = tous(reponse, "TRSP").flatMap((trsp) => {
    const id = valeur(trsp, "TRJ/Identifiant") ?? undefined;
    return diagnostics(trsp, "DIAGNOSTIC").map((d) => ({ ...d, trajet: id }));
  });

  const clauseRemplie = clause !== null && clause !== "";
  const certificatRempli = certificat !== null && certificat !== "";

  return {
    clause: clauseRemplie ? clause : null,
    certificat: certificatRempli ? certificat : null,
    diagnostics: [...parFacture, ...parTrajet],
    recevable: clauseRemplie && certificatRempli,
  };
}

/** Lit la réponse de WS_FT3 — `SE_AVAL_FACTRANSP`, l'accusé de réception. */
export function lireAccuseReception(xml: string): AccuseReception {
  const racine = lireDocument(xml);
  const reponse = trouver(racine, "SE_AVAL_FACTRANSP");
  if (!reponse) {
    throw new Error("Réponse WS_FT3 illisible : aucun SE_AVAL_FACTRANSP.");
  }
  const facture = trouver(reponse, "FACTURE");
  if (!facture) throw new Error("Réponse WS_FT3 illisible : aucune FACTURE.");

  return {
    numeroFacture: valeur(facture, "Numero") ?? "",
    dateFacture: valeur(facture, "DateFacturation") ?? "",
    numeroLot: valeur(facture, "ENVELOPPE/Lot") ?? "",
    grandRegime: valeur(facture, "COUVERTURE/GrandRegime"),
    organisme: valeur(facture, "COUVERTURE/Organisme"),
    entiteGestion: valeur(facture, "COUVERTURE/EntiteGestion"),
    organismeDestinataire: valeur(facture, "OrgDest") ?? "",
    dateTraitement: valeur(facture, "DateTraitement"),
    diagnostics: diagnostics(facture, "DIAGNOSTIC"),
  };
}
