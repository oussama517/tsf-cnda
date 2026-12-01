// =============================================================================
// Le test technique CNDA « Gestion des messages de service ».
//
//   « Réaliser une facture. La mettre en lot et en fichier. Modifier le numéro
//     d'émetteur (Type 0 Pos. 6-19) en le remplaçant par XXXXXXXXXXXXXX.
//     Transmettre le flux. Récupérer dans la BAL de l'émetteur le message de
//     service de type 2111 retourné. »            — cahier de tests v03.00.00
//
// Ce module remet le fichier ALTÉRÉ — produit en base par
// `b2_technical_test_file`, jamais stocké — et suit les deux règles de la
// remise d'un lot réel (`envoi.ts`) :
//
//   1. ce que la consignation refuserait, la base le dit AVANT la remise ;
//   2. si la consignation échoue malgré tout, le reçu est rendu en entier.
//
// Il vérifie aussi, avant de rien remettre, que l'altération est EXACTEMENT
// celle du cahier : les quatorze caractères des positions 6 à 19 du type 000,
// et rien d'autre. Le message garde son sujet réel : c'est lui que le Frontal
// cite en retour, et par lui que le 2111 se rattache au lot.
//
// Il est séparé de `envoi.ts` à dessein : la remise d'un lot réel n'en est pas
// modifiée d'une ligne.
// =============================================================================

import type { EnveloppeSmtp, FichierB2, RecuTransmission, TransportProvider } from "./transport.ts";
import type { ReponseEnvoi } from "./envoi.ts";

export const EMETTEUR_ALTERE = "XXXXXXXXXXXXXX";

/** Le fichier altéré, tel que la base le dérive du fichier du lot. */
export interface FichierTestTechnique {
  readonly filename: string;
  readonly content: string;
  readonly recordCount: number;
  /** Le numéro émetteur qu'occupaient les positions 6 à 19. */
  readonly alteredFrom: string;
}

/** Ce dont le test a besoin de la base — `BaseTsf` en production. */
export interface BaseTestTechnique {
  fichierDuLot(batchId: string): Promise<FichierB2>;
  fichierTestTechnique(batchId: string): Promise<FichierTestTechnique>;
  enveloppeDuLot(batchId: string): Promise<EnveloppeSmtp>;
  verifierTestTechnique(batchId: string, sujet: string): Promise<void>;
  journaliserTestTechnique(batchId: string, recu: RecuTransmission, enveloppe: EnveloppeSmtp): Promise<void>;
}

function texte(erreur: unknown): string {
  return erreur instanceof Error ? erreur.message : String(erreur);
}

async function sha256Hex(contenu: string): Promise<string> {
  const empreinte = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(contenu));
  return [...new Uint8Array(empreinte)].map((o) => o.toString(16).padStart(2, "0")).join("");
}

/**
 * L'altération est-elle exactement celle du cahier ? Rend le motif du refus,
 * ou `null` si le fichier altéré ne diffère du fichier du lot que par les
 * positions 6 à 19 de son premier enregistrement, qui valent XXXXXXXXXXXXXX.
 */
export function ecartAlteration(origine: string, altere: string): string | null {
  const [teteOrigine, ...resteOrigine] = origine.split("\n");
  const [teteAltere, ...resteAltere] = altere.split("\n");
  if (!teteAltere || teteAltere.slice(5, 19) !== EMETTEUR_ALTERE) {
    return `le type 000 ne porte pas ${EMETTEUR_ALTERE} en positions 6 à 19`;
  }
  if (teteAltere.length !== teteOrigine.length
      || teteAltere.slice(0, 5) !== teteOrigine.slice(0, 5)
      || teteAltere.slice(19) !== teteOrigine.slice(19)) {
    return "le type 000 diffère du fichier du lot hors des positions 6 à 19";
  }
  if (resteAltere.join("\n") !== resteOrigine.join("\n")) {
    return "les enregistrements qui suivent le type 000 diffèrent du fichier du lot";
  }
  return null;
}

/** Remet le fichier du test technique au Frontal, et le consigne. */
export async function envoyerTestTechnique(
  base: BaseTestTechnique,
  transport: TransportProvider,
  batchId: string,
  chiffre: boolean,
): Promise<ReponseEnvoi> {
  if (transport.nom !== "smtp_cnda") {
    return {
      statut: 409,
      corps: { envoye: false, refus: `le test technique s'adresse au Frontal : transport « ${transport.nom} » refusé` },
    };
  }
  if (chiffre) {
    return {
      statut: 409,
      corps: { envoye: false, refus: "le test technique est un test de recette CNDA : flux en clair seulement" },
    };
  }

  const origine = await base.fichierDuLot(batchId);
  const technique = await base.fichierTestTechnique(batchId);
  const ecart = ecartAlteration(origine.content, technique.content);
  if (ecart) {
    return { statut: 422, corps: { envoye: false, refus: `altération non conforme au cahier : ${ecart}` } };
  }

  const enveloppe = await base.enveloppeDuLot(batchId);

  // RÈGLE 1. La consignation serait-elle acceptée ? Si non, rien ne part.
  try {
    await base.verifierTestTechnique(batchId, enveloppe.subject);
  } catch (erreur) {
    return {
      statut: 422,
      corps: {
        envoye: false,
        refus: "la base refuserait de consigner ce test : rien n'est remis au transport",
        erreur: texte(erreur),
      },
    };
  }

  // Le nom et l'identification restent ceux du lot : seul l'émetteur change.
  const fichier: FichierB2 = {
    batchId,
    filename: origine.filename,
    content: technique.content,
    sha256: await sha256Hex(technique.content),
    fileId: origine.fileId,
    recordCount: origine.recordCount,
  };

  const recu = await transport.sendB2(fichier, enveloppe);
  const accuse = {
    envoye: recu.accepte,
    testTechnique: true,
    transport: transport.nom,
    fichier: fichier.filename,
    identifiantFichier: fichier.fileId,
    emetteurTransmis: EMETTEUR_ALTERE,
    emetteurReel: technique.alteredFrom,
    sha256Transmis: fichier.sha256,
    sha256FichierDuLot: origine.sha256,
    sujet: enveloppe.subject,
    compostage: enveloppe.compostage,
    destinataire: enveloppe.recipientAddress,
    natureDuContenu: enveloppe.contentDescription,
    remoteMessageId: recu.remoteMessageId,
    erreur: recu.accepte ? null : { code: recu.errorCode, message: recu.errorMessage },
  };

  // RÈGLE 2. Le reçu survit à une consignation manquée.
  try {
    await base.journaliserTestTechnique(batchId, recu, enveloppe);
  } catch (erreur) {
    console.error(JSON.stringify({ evenement: "test_technique_non_consigne", batchId, ...accuse, cause: texte(erreur) }));
    return {
      statut: 500,
      corps: {
        ...accuse,
        consigne: false,
        erreurConsignation: texte(erreur),
        consigne_a_faire: "le transport a rendu ce reçu mais la base ne l'a pas enregistré : ne pas renvoyer ce test",
      },
    };
  }

  return { statut: recu.accepte ? 200 : 502, corps: { ...accuse, consigne: true } };
}
