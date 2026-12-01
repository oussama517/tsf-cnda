// =============================================================================
// RSAES-PKCS1-v1_5, chiffrement à la clé publique (RFC 8017 § 7.2.1).
//
// POURQUOI CE MODULE EXISTE
//
// CMS désigne par `rsaEncryption` le transport de clé RSAES-PKCS1-v1_5 (RFC
// 5652), et c'est ce que le frontal déchiffre. Web Crypto ne l'offre pas — il
// ne connaît que RSA-OAEP. Le transport passait donc par `node:crypto`
// (`createPublicKey`, `publicEncrypt`) : juste sous Node, où tournent les
// tests, mais refusé par le moteur Deno de Supabase Edge (« Invalid key type »),
// constaté à l'aperçu du premier test de campagne, le 15/09/2026.
//
// Le calcul se fait à la clé PUBLIQUE et tient en quelques lignes : remplissage
// aléatoire non nul, puis m^e mod n en BigInt. Aucun secret n'y est manipulé
// hormis la clé de session à envelopper ; aucune dépendance au moteur.
// =============================================================================

import { enfants, lire, lireOid } from "./der.ts";

const OID_RSA_ENCRYPTION = "1.2.840.113549.1.1.1";
const TAG_BIT_STRING = 0x03;
/** RFC 8017 § 7.2.1 : au moins huit octets de remplissage, d'où k − 11. */
const SURCOUT_PKCS1 = 11;

export interface ClePubliqueRsa {
  readonly module: bigint;
  readonly exposant: bigint;
  /** La taille du module, en octets. */
  readonly taille: number;
}

/** Lit un SubjectPublicKeyInfo RSA (le DER tel que le porte le certificat). */
export function lireClePubliqueRsa(spkiDer: Uint8Array): ClePubliqueRsa {
  const [algorithme, cle] = enfants(lire(spkiDer));
  const oidAlgorithme = lireOid(enfants(algorithme)[0]);
  if (oidAlgorithme !== OID_RSA_ENCRYPTION) {
    throw new Error(`La clé publique n'est pas une clé RSA (algorithme ${oidAlgorithme}).`);
  }
  if (cle.tag !== TAG_BIT_STRING || cle.valeur[0] !== 0) {
    throw new Error("La clé publique RSA n'est pas une chaîne de bits alignée.");
  }
  const [module, exposant] = enfants(lire(cle.valeur, 1));
  const octetsModule = sansZerosDeTete(module.valeur);
  return {
    module: versEntier(octetsModule),
    exposant: versEntier(exposant.valeur),
    taille: octetsModule.length,
  };
}

/**
 * Chiffre `message` pour `cle` selon RSAES-PKCS1-v1_5. Le remplissage est tiré
 * au sort à chaque appel : deux chiffrements du même message diffèrent.
 */
export function chiffrerRsaPkcs1v15(
  cle: ClePubliqueRsa,
  message: Uint8Array,
  aleatoire: (n: number) => Uint8Array = (n) => crypto.getRandomValues(new Uint8Array(n)),
): Uint8Array {
  const k = cle.taille;
  if (message.length > k - SURCOUT_PKCS1) {
    throw new Error(`Message de ${message.length} octets : RSAES-PKCS1-v1_5 en admet ${k - SURCOUT_PKCS1} au plus pour cette clé.`);
  }

  // EM = 0x00 ‖ 0x02 ‖ PS ‖ 0x00 ‖ M, PS fait d'octets aléatoires NON NULS.
  const remplissage = new Uint8Array(k - message.length - 3);
  let rempli = 0;
  while (rempli < remplissage.length) {
    for (const octet of aleatoire(remplissage.length - rempli + 16)) {
      if (octet !== 0 && rempli < remplissage.length) remplissage[rempli++] = octet;
    }
  }
  const em = new Uint8Array(k);
  em[1] = 0x02;
  em.set(remplissage, 2);
  em.set(message, 3 + remplissage.length);

  return versOctets(puissanceModulaire(versEntier(em), cle.exposant, cle.module), k);
}

export function puissanceModulaire(base: bigint, exposant: bigint, module: bigint): bigint {
  let resultat = 1n;
  let b = base % module;
  let e = exposant;
  while (e > 0n) {
    if (e & 1n) resultat = (resultat * b) % module;
    e >>= 1n;
    b = (b * b) % module;
  }
  return resultat;
}

function sansZerosDeTete(octets: Uint8Array): Uint8Array {
  let i = 0;
  while (i < octets.length - 1 && octets[i] === 0) i++;
  return octets.subarray(i);
}

export function versEntier(octets: Uint8Array): bigint {
  let hex = "";
  for (const o of octets) hex += o.toString(16).padStart(2, "0");
  return hex === "" ? 0n : BigInt("0x" + hex);
}

export function versOctets(valeur: bigint, taille: number): Uint8Array {
  const hex = valeur.toString(16).padStart(taille * 2, "0");
  if (hex.length > taille * 2) throw new Error("Entier trop grand pour la taille demandée.");
  const sortie = new Uint8Array(taille);
  for (let i = 0; i < taille; i++) sortie[i] = parseInt(hex.slice(2 * i, 2 * i + 2), 16);
  return sortie;
}
