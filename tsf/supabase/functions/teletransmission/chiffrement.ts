// =============================================================================
// Le chiffrement de transport, de bout en bout.
//
// L'ORDRE DES OPÉRATIONS EST IMPOSÉ
//
// ETS-DT-001 § 4.1.5 le décrit étape par étape, et l'ordre n'est pas indifférent :
//
//   0. « Le fichier est éventuellement compressé. Dans ce cas, le champ
//      Content-Description du message SMTP possède un troisième sous-champ
//      valorisé à Z. »
//   1. « Le fichier est encapsulé dans une entité MIME. Celle-ci ne doit
//      contenir qu'un et un seul fichier. » Sa forme exacte est donnée par
//      l'annexe A3-1 : Content-Type « Application/EDI-consent »,
//      Content-Transfer-Encoding « BASE64 », Content-Description
//      « nature/norme » ou « nature/norme/Z » — les trois obligatoires.
//   2. « L'entité MIME est chiffrée conformément à la RFC 5751 ; elle doit être
//      chiffrée une seule fois et ne doit pas être signée. »
//   3. « L'objet CMS est encapsulé dans une entité S/MIME. »
//   4. « L'entité S/MIME est attachée à un message SMTP. »
//
// Et § 4.1.5 encore : « En cas de compression, celle-ci doit s'effectuer AVANT
// le chiffrement du fichier. » Compresser après ne gagnerait d'ailleurs rien —
// un contenu chiffré ne se compresse pas.
//
// RIEN NE PART SANS VÉRIFICATION
//
// § 6.2.4 : « Le logiciel de chiffrement vérifie que le certificat n'est pas
// dans la liste de révocation avant de chiffrer. » Les six contrôles passent
// donc AVANT, et un seul échec suffit à refuser. Chiffrer vers un certificat
// révoqué produirait un flux que l'AM refusera, et le refus reviendrait deux
// jours plus tard sous forme de message de service.
//
// CE QUI RESTE DEHORS
//
// Aucun paramètre du GIE. Le certificat, les valeurs attendues du sujet,
// l'adresse du destinataire et la décision de compresser sont tous FOURNIS à ce
// module. Il ne lit aucune variable d'environnement et ne connaît aucune
// adresse : c'est ce qui le rend éprouvable hors ligne, avec des certificats de
// laboratoire, et raccordable sans le modifier le jour où le GIE remet les
// siens.
// =============================================================================

import { chiffrerCms } from "./cms.ts";
import { hex } from "./der.ts";
import { verifierCertificat, type AttendusCertificat, type Certificat } from "./x509.ts";

/** RG_EM120 : « la taille du fichier (compressé ou non) est limitée à 7 méga octets ». */
export const TAILLE_MAXIMALE = 7 * 1024 * 1024;

export interface DemandeChiffrement {
  /**
   * Le nom du fichier. Il n'entre pas dans l'entité MIME — l'annexe A3-1 n'y
   * prévoit aucun Content-Disposition — mais il reste dans la trace, pour
   * savoir quel fichier un refus concernait.
   */
  readonly nomFichier: string;
  /** Le fichier B2 en clair. */
  readonly contenu: Uint8Array;
  /** Compresser avant de chiffrer. La décision appartient à l'appelant. */
  readonly compresser: boolean;
  /**
   * La nature et la norme du fichier, SANS le suffixe de compression :
   * « IRIS/B2 », ou « IRISTEST/B2 » pour un message de test (ETS-DT-001
   * § 6.3.2).
   *
   * L'annexe A3-1 la rend obligatoire DANS l'entité MIME qui porte le fichier :
   * c'est elle que le Frontal lit une fois le message déchiffré. Le chiffreur y
   * ajoute lui-même « /Z » quand il compresse, pour que la description et le
   * contenu ne puissent pas se contredire.
   */
  readonly descriptionContenu: string;
  /** Le certificat du destinataire, tel qu'il a été téléchargé. */
  readonly certificat: Certificat;
  /** Ce que le certificat doit porter, selon la configuration. */
  readonly attendus: AttendusCertificat;
  /**
   * La dérogation des tests 6.9.1.2 et 6.9.1.4 de VALID-PTV-001 v1.06 :
   * chiffrer VOLONTAIREMENT avec le certificat hors d'usage que le GIE impose,
   * pour provoquer le 4000 attendu. Elle ne s'applique qu'à un certificat que
   * la liste installée nomme, ou qui est périmé — une AC retire de sa liste un
   * certificat expiré : c'est le cas de celui remis le 15/09/2026, périmé le
   * 30/01/2026. Elle n'écarte que ces deux constats ; une chaîne rompue, un
   * sujet faux, une adresse ou un usage de clé erronés restent bloquants.
   */
  readonly derogationRevocation?: string;
}

export interface TraceChiffrement {
  readonly nomFichier: string;
  readonly certificatSerie: string;
  readonly certificatSujet: string;
  readonly certificatValideJusquau: string;
  readonly revocationVerifiee: boolean;
  readonly algorithmeContenu: string;
  readonly algorithmeCle: string;
  readonly vecteurInitialisation: string;
  readonly tailleClaire: number;
  readonly tailleCompressee: number | null;
  readonly tailleChiffree: number;
  readonly compresse: boolean;
  /** Le Content-Description porté par l'entité chiffrée, suffixe compris. */
  readonly descriptionContenu: string;
  /** Vide, sauf quand la dérogation de campagne a réellement écarté une révocation. */
  readonly derogationRevocation: string;
}

export interface FluxChiffre {
  /** L'objet CMS, en DER binaire — § 6.2.4 : « pas d'encodage base 64 ». */
  readonly cmsDer: Uint8Array;
  /** Le même, encodé pour la couche MIME, qui elle l'exige en BASE64. */
  readonly base64: string;
  readonly compresse: boolean;
  /** Le suffixe à ajouter à la description de contenu : « /Z » ou rien. */
  readonly suffixeDescription: string;
  readonly destinataires: string[];
  /** Tout ce qu'il faut pour diagnostiquer un refus sans rejouer l'envoi. */
  readonly trace: TraceChiffrement;
}

/** Un refus motivé, avec le détail de ce qui a échoué. */
export class ChiffrementRefuse extends Error {
  readonly code: string;
  readonly echecs: Array<{ code: string; message: string }>;

  constructor(code: string, message: string, echecs: Array<{ code: string; message: string }> = []) {
    super(message);
    this.name = "ChiffrementRefuse";
    this.code = code;
    this.echecs = echecs;
  }
}

/**
 * La couture du chiffrement.
 *
 * Une interface pour une implémentation, comme pour le transport : la seconde
 * est prévisible. ETS-DT-001 § 6.1.2 décrit une « API de chiffrement » que le
 * logiciel de facturation appelle en direct, et § 6.1.3 des outils du marché.
 * Le jour où l'un ou l'autre s'impose, il prend cette place sans que rien
 * d'autre bouge.
 */
export interface ChiffreurFlux {
  readonly nom: string;
  chiffrer(demande: DemandeChiffrement): Promise<FluxChiffre>;
}

export class ChiffreurCms implements ChiffreurFlux {
  readonly nom = "cms_aes128_rsa";

  async chiffrer(demande: DemandeChiffrement): Promise<FluxChiffre> {
    // --- La description de contenu, exigée par l'annexe A3-1 ----------------
    //
    // « nature/norme », deux sous-champs exactement. Une valeur qui porterait
    // déjà « /Z » laisserait l'appelant décider de la compression à la place du
    // chiffreur — et l'entité pourrait alors annoncer un contenu qu'elle ne
    // porte pas, ce qui vaut un message de service 1050.
    if (!/^[A-Z]+\/[A-Z0-9]+$/.test(demande.descriptionContenu)) {
      throw new ChiffrementRefuse(
        "description_invalide",
        `« ${demande.descriptionContenu} » n'est pas une description de contenu « nature/norme » ` +
          "au sens d'ETS-DT-001 annexe A3-1 (par exemple « IRIS/B2 » ou « IRISTEST/B2 »).",
      );
    }
    const description = demande.descriptionContenu + (demande.compresser ? "/Z" : "");

    // --- Les six vérifications, AVANT toute chose ---------------------------
    const verdict = await verifierCertificat(demande.certificat, demande.attendus);

    // La dérogation de campagne : elle ne vaut que pour un certificat hors
    // d'usage — nommé par la liste installée, ou périmé. Un certificat imposé
    // encore valide et que la liste ne nomme pas n'a rien de révoqué : elle
    // n'écarte alors rien.
    const lcr = demande.attendus.listeRevocation;
    const nommeParLaListe = lcr !== null && lcr.revoques.has(demande.certificat.serie);
    const perime = (demande.attendus.maintenant ?? new Date()) > demande.certificat.finValidite;
    const derogationApplicable = Boolean(demande.derogationRevocation) && (nommeParLaListe || perime);
    const ecartes = new Set(derogationApplicable
      ? [...(nommeParLaListe ? ["non_revoque"] : []), ...(perime ? ["validite_dates"] : [])]
      : []);
    const echecs = verdict.echecs.filter((e) => !ecartes.has(e.code));
    const motifDerogation = !derogationApplicable
      ? ""
      : nommeParLaListe
      ? demande.derogationRevocation!
      : `${demande.derogationRevocation} — périmé le ${
        demande.certificat.finValidite.toISOString().slice(0, 10)
      }, donc retiré de la liste de révocation`;

    if (echecs.length > 0) {
      throw new ChiffrementRefuse(
        "certificat_refuse",
        `Le certificat du destinataire ne satisfait pas ${echecs.length} des six vérifications d'ETS-DT-001 § 6.2.4.`,
        echecs,
      );
    }

    const tailleClaire = demande.contenu.length;

    // --- 0. Compression, avant le chiffrement -------------------------------
    let charge = demande.contenu;
    let tailleCompressee: number | null = null;
    if (demande.compresser) {
      charge = await compresserGzip(demande.contenu);
      tailleCompressee = charge.length;
    }

    // RG_EM120 : le plafond porte sur le fichier, compressé ou non. On le
    // vérifie sur ce qui part réellement.
    if (charge.length > TAILLE_MAXIMALE) {
      throw new ChiffrementRefuse(
        "taille_excessive",
        `Le fichier fait ${charge.length} octets ; RG_EM120 limite la taille à ${TAILLE_MAXIMALE} octets, compressé ou non.`,
      );
    }

    // --- 1. Une entité MIME, un seul fichier --------------------------------
    const entiteMime = entiteMimeDuFichier(charge, description);

    // --- 2. Le chiffrement, une seule fois, sans signature ------------------
    const objet = await chiffrerCms(entiteMime, [demande.certificat]);

    return {
      cmsDer: objet.der,
      base64: enBase64(objet.der),
      compresse: demande.compresser,
      // § 4.1.5 : le troisième sous-champ de la description de contenu.
      suffixeDescription: demande.compresser ? "/Z" : "",
      destinataires: objet.destinataires,
      trace: {
        nomFichier: demande.nomFichier,
        certificatSerie: demande.certificat.serie,
        certificatSujet: Object.entries(demande.certificat.sujet)
          .map(([k, v]) => `${k}=${v}`).join(", "),
        certificatValideJusquau: demande.certificat.finValidite.toISOString(),
        revocationVerifiee: demande.attendus.listeRevocation !== null,
        algorithmeContenu: "AES-128-CBC",
        algorithmeCle: "RSAES-PKCS1-v1_5",
        vecteurInitialisation: hex(objet.vecteurInitialisation),
        tailleClaire,
        tailleCompressee,
        tailleChiffree: objet.der.length,
        compresse: demande.compresser,
        descriptionContenu: description,
        derogationRevocation: motifDerogation,
      },
    };
  }
}

/**
 * L'entité MIME intérieure — celle qui est chiffrée.
 *
 * Sa forme est celle de l'annexe A3-1 d'ETS-DT-001, « Entité MIME contenant le
 * fichier », et rien d'autre :
 *
 *   Content-Type : Application/EDI-consent                    — obligatoire
 *   Content-Transfer-Encoding : BASE64                        — obligatoire
 *   Content-Description : nature/norme ou nature/norme/Z      — obligatoire
 *   ligne vide, puis le fichier
 *
 * Le type n'est pas un choix de style : le code rejet 1040 de l'annexe 1 est
 * « Content-Type différent de APPLICATION/EDI-consent ». Et la description est
 * celle que le Frontal lit une fois le message déchiffré.
 *
 * Aucun Content-Disposition : l'annexe n'en prévoit pas, et le Frontal
 * identifie le fichier par son type 000, pas par un nom.
 *
 * « Celle-ci ne doit contenir qu'un et un seul fichier » : pas de multipart, pas
 * de préambule.
 */
function entiteMimeDuFichier(contenu: Uint8Array, description: string): Uint8Array {
  const texte = [
    "Content-Type: Application/EDI-consent",
    "Content-Transfer-Encoding: BASE64",
    `Content-Description: ${description}`,
    "",
    enBase64(contenu),
    "",
  ].join("\r\n");
  return new TextEncoder().encode(texte);
}

/**
 * Le flux EN CLAIR des deux tests du § 6.9.2 de VALID-PTV-001 v1.06.
 *
 * ETS-DT-001 § 4.1.5 sans ses étapes 2 et 3 : le fichier, éventuellement
 * compressé (0), porté par l'entité MIME de l'annexe A3-1 (1), attachée au
 * message (4). Le frontal peut le recevoir d'un « autres PS » : l'annexe 1 ne
 * rend pas le 4020 « Flux non chiffré » applicable aux flux IR.
 *
 * Aucun certificat : rien n'est chiffré, donc rien n'est à vérifier. Le plafond
 * de RG_EM120, lui, vaut « compressé ou non ».
 */
export interface FluxEnClair {
  readonly enClair: true;
  /** Le fichier, compressé s'il y a lieu, en BASE64 par lignes de 76. */
  readonly base64: string;
  readonly compresse: boolean;
  /** Le suffixe à ajouter à la description de contenu : « /Z » ou rien. */
  readonly suffixeDescription: string;
  readonly tailleClaire: number;
  readonly tailleCompressee: number | null;
}

export async function preparerFluxEnClair(contenu: Uint8Array, compresser: boolean): Promise<FluxEnClair> {
  const charge = compresser ? await compresserGzip(contenu) : contenu;
  if (charge.length > TAILLE_MAXIMALE) {
    throw new ChiffrementRefuse(
      "taille_excessive",
      `Le fichier fait ${charge.length} octets ; RG_EM120 limite la taille à ${TAILLE_MAXIMALE} octets, compressé ou non.`,
    );
  }
  return {
    enClair: true,
    base64: enBase64(charge),
    compresse: compresser,
    suffixeDescription: compresser ? "/Z" : "",
    tailleClaire: contenu.length,
    tailleCompressee: compresser ? charge.length : null,
  };
}

/**
 * Compression GZIP.
 *
 * RG_EM120 : « L'algorithme de compression utilisé est référencé dans la
 * RFC 1952 — GZIP file format specification version 4.3 — ou supérieur. Il est
 * disponible dans la librairie publique ZLIB 1.1.3 ou supérieure. »
 *
 * `CompressionStream("gzip")` produit exactement ce format, et existe à
 * l'identique sous Deno et sous Node : la même ligne de code sert en production
 * et en test.
 */
export async function compresserGzip(contenu: Uint8Array): Promise<Uint8Array> {
  const flux = new Blob([contenu]).stream().pipeThrough(new CompressionStream("gzip"));
  return new Uint8Array(await new Response(flux).arrayBuffer());
}

/** Décompression, pour les retours : « les flux retours sont également compressés ». */
export async function decompresserGzip(contenu: Uint8Array): Promise<Uint8Array> {
  const flux = new Blob([contenu]).stream().pipeThrough(new DecompressionStream("gzip"));
  return new Uint8Array(await new Response(flux).arrayBuffer());
}

/** Base 64 par lignes de 76 caractères, comme l'attend un corps MIME. */
export function enBase64(octets: Uint8Array): string {
  let binaire = "";
  for (const octet of octets) binaire += String.fromCharCode(octet);
  const brut = btoa(binaire);
  return (brut.match(/.{1,76}/g) ?? []).join("\r\n");
}
