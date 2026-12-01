// =============================================================================
// La remise d'un lot : contrôler, s'assurer qu'elle pourra être consignée,
// remettre, consigner — et ne jamais perdre un reçu.
//
// POURQUOI CE MODULE
//
// Le 18/09/2026 à 07:34:58 UTC, le relais SMTP a accepté le lot LOT-2026-001
// de la recette CNDA ; la consignation a été refusée ensuite, l'exception a
// remonté, et la réponse n'a rendu qu'une erreur. Le texte du « 250 », qui
// porte l'identifiant de file, et le compostage du sujet n'existaient plus
// nulle part. La base disait le lot « jamais transmis ».
//
// Deux règles en sortent :
//
//   1. Ce que la consignation refuserait, la base le dit AVANT la remise
//      (`check_transmission_recordable`) : rien ne part qui ne pourrait être
//      consigné.
//   2. Si la consignation échoue malgré tout, le reçu est rendu en entier et
//      écrit au journal de la fonction. Un envoi parti ne disparaît plus.
// =============================================================================

import type { EnveloppeSmtp, FichierB2, RecuTransmission, TransportProvider } from "./transport.ts";

/** Ce dont la remise a besoin de la base — `BaseTsf` en production. */
export interface BaseEnvoi {
  controlerAvantEnvoi(batchId: string): Promise<Array<{ code: string; severity: string; message: string }>>;
  fichierDuLot(batchId: string): Promise<FichierB2>;
  enveloppeDuLot(batchId: string): Promise<EnveloppeSmtp>;
  verifierConsignable(
    batchId: string,
    transport: TransportProvider["nom"],
    sujet: string,
    chiffre: boolean,
  ): Promise<void>;
  journaliserTentative(
    batchId: string,
    transport: TransportProvider["nom"],
    recu: RecuTransmission,
    enveloppe?: EnveloppeSmtp,
  ): Promise<void>;
}

export interface ReponseEnvoi {
  readonly statut: number;
  readonly corps: Readonly<Record<string, unknown>>;
}

function texte(erreur: unknown): string {
  return erreur instanceof Error ? erreur.message : String(erreur);
}

/**
 * Remet le lot au transport. `chiffre` dit si CE transport chiffrera le flux :
 * l'identifiant de chiffrement GIE n'est exigé que dans ce cas.
 */
export async function envoyerLot(
  base: BaseEnvoi,
  transport: TransportProvider,
  batchId: string,
  chiffre: boolean,
): Promise<ReponseEnvoi> {
  // On ne dérange pas le Frontal avec un fichier qu'il rejettera : le contrôle
  // avant envoi passe d'abord.
  const anomalies = await base.controlerAvantEnvoi(batchId);
  const bloquantes = anomalies.filter((a) => a.severity === "error");
  if (bloquantes.length > 0) {
    return { statut: 422, corps: { envoye: false, anomalies: bloquantes } };
  }

  const fichier = await base.fichierDuLot(batchId);
  // L'enveloppe se compose EN BASE : sujet au profil « autres PS », description
  // de contenu qui sépare la recette du réel, adresse AMO dérivée du fichier.
  // Le client SMTP n'en invente aucune part.
  const enveloppe = await base.enveloppeDuLot(batchId);

  // RÈGLE 1. La consignation serait-elle acceptée ? Si non, rien ne part.
  try {
    await base.verifierConsignable(batchId, transport.nom, enveloppe.subject, chiffre);
  } catch (erreur) {
    return {
      statut: 422,
      corps: {
        envoye: false,
        refus: "la base refuserait de consigner cet envoi : rien n'est remis au transport",
        erreur: texte(erreur),
      },
    };
  }

  const recu = await transport.sendB2(fichier, enveloppe);
  const accuse = {
    envoye: recu.accepte,
    transport: transport.nom,
    fichier: fichier.filename,
    identifiantFichier: fichier.fileId,
    sha256: fichier.sha256,
    sujet: enveloppe.subject,
    compostage: enveloppe.compostage,
    destinataire: enveloppe.recipientAddress,
    natureDuContenu: enveloppe.contentDescription,
    remoteMessageId: recu.remoteMessageId,
    erreur: recu.accepte ? null : { code: recu.errorCode, message: recu.errorMessage },
  };

  // RÈGLE 2. Le reçu survit à une consignation manquée.
  try {
    await base.journaliserTentative(batchId, transport.nom, recu, enveloppe);
  } catch (erreur) {
    console.error(JSON.stringify({ evenement: "remise_non_consignee", batchId, ...accuse, cause: texte(erreur) }));
    return {
      statut: 500,
      corps: {
        ...accuse,
        consigne: false,
        erreurConsignation: texte(erreur),
        consigne_a_faire: "le transport a rendu ce reçu mais la base ne l'a pas enregistré : ne pas renvoyer ce lot",
      },
    };
  }

  return { statut: recu.accepte ? 200 : 502, corps: { ...accuse, consigne: true } };
}
