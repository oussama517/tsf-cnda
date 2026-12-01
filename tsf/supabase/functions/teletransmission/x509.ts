// =============================================================================
// Certificats et listes de révocation.
//
// CE QUE CE MODULE DOIT ÉTABLIR
//
// ETS-DT-001 § 6.2.4 énumère six vérifications, et les impose AVANT de
// chiffrer :
//
//   « contrôle de parenté (chaîne de confiance) du certificat ;
//     date de début et de fin de validité du certificat correcte (incluant la
//     date du jour) ;
//     certificat non révoqué (certificat non présent dans la liste de
//     révocation des certificats) ;
//     contrôle du champ Objet du certificat […] C=FR, O=GIE-SESAM-VITALE,
//     OU=AC-FACTURATION, CN=adresse email du destinataire ;
//     l'extension Subject Alternative Name contient l'adresse e-mail […] du
//     type XXYYY@YYY.XX.rss.fr ;
//     Vérification du Key Usage (extension critique). Le Key Usage doit
//     contenir Digital Signature, KeyEncipherment, NonRepudiation. »
//
// Les six sont implémentées. Aucune n'est simulée : la parenté vérifie une
// vraie signature, la révocation lit une vraie liste.
//
// CE QUI N'EST PAS ÉCRIT EN DUR
//
// Les valeurs attendues du champ Objet. Les documents en donnent deux jeux —
// « O=GIE-SESAM-VITALE, OU=AC-FACTURATION » en production, « O=SESAM-VITALE-
// TEST-2034, OU=AC-FACTURATION-TEST » en validation (VALID-PTV-001 § 5.5) — et
// rien ne dit qu'ils ne bougeront pas. Ce sont donc des paramètres, fournis par
// la configuration, jamais des constantes de ce fichier.
// =============================================================================

import {
  enfants,
  lire,
  lireDate,
  lireEntierHex,
  lireOid,
  lireTexte,
  TAG,
  type Element,
} from "./der.ts";

const OID_ATTRIBUT: Record<string, string> = {
  "2.5.4.3": "CN",
  "2.5.4.6": "C",
  "2.5.4.7": "L",
  "2.5.4.8": "ST",
  "2.5.4.10": "O",
  "2.5.4.11": "OU",
  "1.2.840.113549.1.9.1": "E",
};

const OID_SAN = "2.5.29.17";
const OID_KEY_USAGE = "2.5.29.15";

export interface Certificat {
  /** Numéro de série, en hexadécimal majuscule. */
  readonly serie: string;
  /** Le même, tel qu'il figurait : un objet CMS le réémet à l'identique. */
  readonly serieBrut: Uint8Array;
  /** L'émetteur tel quel, pour l'identifier dans un objet CMS. */
  readonly emetteurDer: Uint8Array;
  readonly emetteur: Record<string, string>;
  /** Le sujet tel quel : deux écritures d'un même nom ne se comparent qu'ainsi. */
  readonly sujetDer: Uint8Array;
  readonly sujet: Record<string, string>;
  readonly debutValidite: Date;
  readonly finValidite: Date;
  /** La clé publique au format SubjectPublicKeyInfo. */
  readonly clePubliqueDer: Uint8Array;
  /** Adresses portées par le SubjectAltName. */
  readonly adresses: string[];
  readonly keyUsage: {
    readonly present: boolean;
    readonly critique: boolean;
    readonly digitalSignature: boolean;
    readonly nonRepudiation: boolean;
    readonly keyEncipherment: boolean;
  };
  /** La partie signée, nécessaire pour vérifier la parenté. */
  readonly tbsDer: Uint8Array;
  readonly signature: Uint8Array;
  readonly algorithmeSignature: string;
  readonly der: Uint8Array;
}

function nomVersObjet(element: Element): Record<string, string> {
  const sortie: Record<string, string> = {};
  for (const rdn of enfants(element)) {
    for (const paire of enfants(rdn)) {
      const [type, valeur] = enfants(paire);
      const cle = OID_ATTRIBUT[lireOid(type)] ?? lireOid(type);
      sortie[cle] = lireTexte(valeur);
    }
  }
  return sortie;
}

/**
 * Un nom X.509 en texte, dans l'ordre du DER, attributs répétés compris.
 *
 * `nomVersObjet()` rend un objet, où deux OU se recouvrent : bon pour comparer
 * une composante, pas pour consigner un nom. Celui-ci sert à la trace — sujet
 * d'un certificat importé, émetteur d'une liste de révocation.
 */
export function nomEnTexte(nomDer: Uint8Array): string {
  const morceaux: string[] = [];
  for (const rdn of enfants(lire(nomDer))) {
    for (const paire of enfants(rdn)) {
      const [type, valeur] = enfants(paire);
      morceaux.push(`${OID_ATTRIBUT[lireOid(type)] ?? lireOid(type)}=${lireTexte(valeur)}`);
    }
  }
  return morceaux.join(", ");
}

export function lireCertificat(der: Uint8Array): Certificat {
  const racine = lire(der);
  const [tbs, algo, signature] = enfants(racine);
  const champs = enfants(tbs);

  // Le champ `version` est un `[0] EXPLICIT` optionnel : quand il est là, tout
  // le reste est décalé d'un cran.
  let i = 0;
  if (champs[0].tag === 0xa0) i = 1;

  const serie = lireEntierHex(champs[i]);
  const emetteur = champs[i + 2];
  const validite = enfants(champs[i + 3]);
  const sujet = champs[i + 4];
  const spki = champs[i + 5];

  // Les extensions vivent dans un `[3] EXPLICIT` en fin de structure.
  let adresses: string[] = [];
  let keyUsage = {
    present: false,
    critique: false,
    digitalSignature: false,
    nonRepudiation: false,
    keyEncipherment: false,
  };

  const extensions = champs.slice(i + 6).find((e) => e.tag === 0xa3);
  if (extensions) {
    for (const ext of enfants(enfants(extensions)[0])) {
      const parties = enfants(ext);
      const id = lireOid(parties[0]);
      const critique = parties.length === 3 && parties[1].valeur[0] !== 0;
      const contenu = lire(parties[parties.length - 1].valeur);

      if (id === OID_SAN) {
        // GeneralName ::= CHOICE ; rfc822Name est le marqueur [1] IMPLICIT.
        adresses = enfants(contenu)
          .filter((g) => g.tag === 0x81)
          .map((g) => lireTexte(g));
      }
      if (id === OID_KEY_USAGE) {
        // BIT STRING : le premier octet compte les bits inutilisés.
        const bits = contenu.valeur.subarray(1);
        const bit = (n: number) => {
          const octet = bits[Math.floor(n / 8)];
          return octet !== undefined && (octet & (0x80 >> (n % 8))) !== 0;
        };
        keyUsage = {
          present: true,
          critique,
          digitalSignature: bit(0),
          nonRepudiation: bit(1),
          keyEncipherment: bit(2),
        };
      }
    }
  }

  return {
    serie,
    serieBrut: champs[i].brut,
    emetteurDer: emetteur.brut,
    emetteur: nomVersObjet(emetteur),
    sujetDer: sujet.brut,
    sujet: nomVersObjet(sujet),
    debutValidite: lireDate(validite[0]),
    finValidite: lireDate(validite[1]),
    clePubliqueDer: spki.brut,
    adresses,
    keyUsage,
    tbsDer: tbs.brut,
    // BIT STRING : on saute l'octet des bits inutilisés, nul pour une signature.
    signature: signature.valeur.subarray(1),
    algorithmeSignature: lireOid(enfants(algo)[0]),
    der,
  };
}

export interface ListeRevocation {
  readonly emetteurDer: Uint8Array;
  readonly emetteur: Record<string, string>;
  readonly emiseLe: Date;
  readonly prochaineLe: Date | null;
  /** Numéros de série révoqués, en hexadécimal majuscule. */
  readonly revoques: Set<string>;
}

export function lireListeRevocation(der: Uint8Array): ListeRevocation {
  const racine = lire(der);
  const tbs = enfants(racine)[0];
  const champs = enfants(tbs);

  // `version` est un INTEGER optionnel en tête.
  let i = champs[0].tag === TAG.INTEGER ? 1 : 0;
  const emetteur = champs[i + 1];
  const emiseLe = lireDate(champs[i + 2]);

  let j = i + 3;
  let prochaineLe: Date | null = null;
  if (champs[j] && (champs[j].tag === TAG.UTC_TIME || champs[j].tag === TAG.GENERALIZED_TIME)) {
    prochaineLe = lireDate(champs[j]);
    j++;
  }

  const revoques = new Set<string>();
  if (champs[j] && champs[j].tag === TAG.SEQUENCE) {
    for (const entree of enfants(champs[j])) {
      revoques.add(lireEntierHex(enfants(entree)[0]));
    }
  }

  return {
    emetteurDer: emetteur.brut,
    emetteur: nomVersObjet(emetteur),
    emiseLe,
    prochaineLe,
    revoques,
  };
}

// --- Les six vérifications --------------------------------------------------

export interface AttendusCertificat {
  /** Les composantes du champ Objet, telles que la configuration les donne. */
  readonly sujetAttendu: Record<string, string>;
  /** L'adresse que le certificat doit porter, en Objet et en SubjectAltName. */
  readonly adresseDestinataire: string;
  /** Les certificats d'autorité installés au préalable (VALID-PTV-001 § 5.3). */
  readonly autorites: Certificat[];
  /** La liste de révocation de l'autorité. Absente = vérification impossible. */
  readonly listeRevocation: ListeRevocation | null;
  /** Le moment auquel on juge la validité. Injecté pour rendre les tests stables. */
  readonly maintenant?: Date;
  /**
   * Admettre une signature sha1WithRSAEncryption. Vrai seulement sous le profil
   * GIE_VALIDATION, où l'IGC OSI de test signe en SHA-1 ; faux partout ailleurs.
   */
  readonly admettreSha1?: boolean;
}

export interface EchecVerification {
  readonly code: string;
  readonly message: string;
}

export interface ResultatVerification {
  readonly conforme: boolean;
  readonly echecs: EchecVerification[];
}

function memeNom(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

/**
 * Les six contrôles d'ETS-DT-001 § 6.2.4.
 *
 * La fonction rend TOUS les échecs, pas seulement le premier : au moment de
 * diagnostiquer un refus en campagne, savoir que trois contrôles échouent vaut
 * mieux que les découvrir un par un.
 */
export async function verifierCertificat(
  certificat: Certificat,
  attendus: AttendusCertificat,
): Promise<ResultatVerification> {
  const echecs: EchecVerification[] = [];
  const maintenant = attendus.maintenant ?? new Date();

  // --- 1. Chaîne de confiance ---------------------------------------------
  // L'autorité recherchée est celle dont le SUJET est l'émetteur du certificat.
  const autorite = attendus.autorites.find((a) => memeNom(a.sujetDer, certificat.emetteurDer));
  if (!autorite) {
    echecs.push({
      code: "chaine_de_confiance",
      message:
        `Aucune autorité installée ne porte le nom émetteur de ce certificat (${
          decrireNom(certificat.emetteur)
        }). VALID-PTV-001 § 5.3 fait installer au préalable les certificats de l'AC Racine et de l'AC FACTURATION.`,
    });
  } else if (!hachageDeSignature(certificat.algorithmeSignature, attendus.admettreSha1 === true)) {
    echecs.push({ code: "chaine_de_confiance", message: motifAlgorithmeRefuse(certificat.algorithmeSignature) });
  } else if (
    !(await signatureValide(
      certificat,
      autorite,
      hachageDeSignature(certificat.algorithmeSignature, attendus.admettreSha1 === true)!,
    ))
  ) {
    echecs.push({
      code: "chaine_de_confiance",
      message:
        "La signature du certificat n'est pas celle de l'autorité qu'il désigne : la parenté n'est pas établie.",
    });
  }

  // --- 2. Dates de validité, jour compris ---------------------------------
  if (maintenant < certificat.debutValidite) {
    echecs.push({
      code: "validite_dates",
      message: `Le certificat n'est pas encore valide : il ne l'est qu'à partir du ${
        certificat.debutValidite.toISOString().slice(0, 10)
      }.`,
    });
  } else if (maintenant > certificat.finValidite) {
    echecs.push({
      code: "validite_dates",
      message: `Le certificat est périmé depuis le ${
        certificat.finValidite.toISOString().slice(0, 10)
      }. ETS-DT-001 § 6.2.2 fait reprendre le nouveau environ quinze jours avant cette date.`,
    });
  }

  // --- 3. Révocation --------------------------------------------------------
  if (!attendus.listeRevocation) {
    echecs.push({
      code: "non_revoque",
      message:
        "Aucune liste de révocation n'est disponible : impossible d'établir que ce certificat n'est pas révoqué. " +
        "Le comportement à tenir dans ce cas n'est documenté nulle part ; refuser est le choix prudent, à confirmer auprès du GIE.",
    });
  } else if (attendus.listeRevocation.revoques.has(certificat.serie)) {
    echecs.push({
      code: "non_revoque",
      message: `Le certificat ${certificat.serie} figure dans la liste de révocation.`,
    });
  } else if (
    attendus.listeRevocation.prochaineLe && maintenant > attendus.listeRevocation.prochaineLe
  ) {
    echecs.push({
      code: "non_revoque",
      message: `La liste de révocation a expiré le ${
        attendus.listeRevocation.prochaineLe.toISOString().slice(0, 10)
      } : elle n'établit plus rien.`,
    });
  }

  // --- 4. Champ Objet -------------------------------------------------------
  for (const [cle, attendu] of Object.entries(attendus.sujetAttendu)) {
    if (certificat.sujet[cle] !== attendu) {
      echecs.push({
        code: "objet_du_certificat",
        message:
          `Le champ Objet porte ${cle}=« ${certificat.sujet[cle] ?? "—"} », attendu « ${attendu} ».`,
      });
    }
  }
  if (certificat.sujet.CN !== attendus.adresseDestinataire) {
    echecs.push({
      code: "objet_du_certificat",
      message:
        `Le nom commun du certificat vaut « ${
          certificat.sujet.CN ?? "—"
        } » et non l'adresse du destinataire « ${attendus.adresseDestinataire} ».`,
    });
  }

  // --- 5. SubjectAltName ----------------------------------------------------
  if (!certificat.adresses.includes(attendus.adresseDestinataire)) {
    echecs.push({
      code: "subject_alt_name",
      message: `Le SubjectAltName ne porte pas « ${attendus.adresseDestinataire} »${
        certificat.adresses.length > 0 ? ` (il porte ${certificat.adresses.join(", ")})` : ""
      }.`,
    });
  }

  // --- 6. Key Usage ---------------------------------------------------------
  const ku = certificat.keyUsage;
  if (!ku.present) {
    echecs.push({
      code: "key_usage",
      message: "Le certificat ne porte pas d'extension Key Usage.",
    });
  } else {
    if (!ku.critique) {
      echecs.push({
        code: "key_usage",
        message: "L'extension Key Usage doit être critique.",
      });
    }
    const manquants = [
      ku.digitalSignature ? null : "Digital Signature",
      ku.keyEncipherment ? null : "KeyEncipherment",
      ku.nonRepudiation ? null : "NonRepudiation",
    ].filter((m): m is string => m !== null);
    if (manquants.length > 0) {
      echecs.push({
        code: "key_usage",
        message: `Le Key Usage ne porte pas ${manquants.join(", ")}.`,
      });
    }
  }

  return { conforme: echecs.length === 0, echecs };
}

const OID_SHA256_RSA = "1.2.840.113549.1.1.11";
const OID_SHA1_RSA = "1.2.840.113549.1.1.5";

/**
 * Le hachage d'une signature RSA PKCS#1 v1.5, d'après l'algorithme déclaré.
 *
 * sha256WithRSAEncryption est admis partout, comme il l'a toujours été.
 * sha1WithRSAEncryption ne l'est QUE sous le profil GIE_VALIDATION : l'IGC OSI
 * de test signe en SHA-1, de l'AC racine de 2013 jusqu'aux certificats des BAL
 * du frontal (relevé sur l'annuaire réel le 14/09/2026). Cette tolérance ne doit
 * rien changer hors de la campagne — ni en recette CNDA, ni en production. Tout
 * autre algorithme ne valide rien.
 */
export function hachageDeSignature(oid: string, admettreSha1: boolean): string | null {
  if (oid === OID_SHA256_RSA) return "SHA-256";
  if (oid === OID_SHA1_RSA && admettreSha1) return "SHA-1";
  return null;
}

/** Pourquoi un algorithme de signature est refusé, dit en clair. */
export function motifAlgorithmeRefuse(oid: string): string {
  return oid === OID_SHA1_RSA
    ? "La signature est en sha1WithRSAEncryption : admise seulement sous le profil GIE_VALIDATION (IGC OSI de test du frontal de Validation)."
    : `L'algorithme de signature ${oid} n'est pas admis.`;
}

async function signatureValide(certificat: Certificat, autorite: Certificat, hachage: string): Promise<boolean> {
  try {
    const cle = await crypto.subtle.importKey(
      "spki",
      autorite.clePubliqueDer,
      { name: "RSASSA-PKCS1-v1_5", hash: hachage },
      false,
      ["verify"],
    );
    return await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      cle,
      certificat.signature,
      certificat.tbsDer,
    );
  } catch {
    // Une clé illisible ou un algorithme inattendu ne « valide » rien.
    return false;
  }
}

function decrireNom(nom: Record<string, string>): string {
  return Object.entries(nom).map(([k, v]) => `${k}=${v}`).join(", ");
}
