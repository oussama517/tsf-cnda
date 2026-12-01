// =============================================================================
// DER — le strict nécessaire pour lire un certificat et écrire un objet CMS.
//
// POURQUOI CE FICHIER EXISTE
//
// Ni Deno ni Node ne savent construire un objet CMS. ETS-DT-001 § 6.2.1 en
// exige un, « conformément à la RFC 5751 », et l'entité MIME doit y être
// « chiffrée une seule fois et non signée ». Il faut donc l'écrire, et pour
// l'écrire il faut savoir encoder du DER.
//
// CE QUE CE MODULE N'EST PAS
//
// Une bibliothèque ASN.1 générale. Il ne connaît que les formes que nos
// structures emploient — séquences, ensembles, entiers, chaînes d'octets,
// identifiants d'objet, marqueurs de contexte — et refuse tout ce qu'il ne sait
// pas lire plutôt que de le deviner.
//
// Il n'emploie aucune API propre à Deno : il tourne à l'identique sous Node,
// ce qui est la condition pour que la chaîne soit éprouvable hors ligne.
// =============================================================================

/** Étiquettes DER employées par nos structures. */
export const TAG = {
  INTEGER: 0x02,
  BIT_STRING: 0x03,
  OCTET_STRING: 0x04,
  NULL: 0x05,
  OID: 0x06,
  UTF8_STRING: 0x0c,
  SEQUENCE: 0x30,
  SET: 0x31,
  PRINTABLE_STRING: 0x13,
  IA5_STRING: 0x16,
  UTC_TIME: 0x17,
  GENERALIZED_TIME: 0x18,
} as const;

// --- Écriture ---------------------------------------------------------------

/**
 * La longueur, en forme définie.
 *
 * DER n'autorise pas la forme indéfinie, et impose la représentation la plus
 * courte : c'est ce qui rend l'encodage unique, et donc vérifiable.
 */
function longueur(n: number): Uint8Array {
  if (n < 0x80) return Uint8Array.from([n]);
  const octets: number[] = [];
  let reste = n;
  while (reste > 0) {
    octets.unshift(reste & 0xff);
    reste = Math.floor(reste / 256);
  }
  return Uint8Array.from([0x80 | octets.length, ...octets]);
}

export function concat(...morceaux: Uint8Array[]): Uint8Array {
  const total = morceaux.reduce((n, m) => n + m.length, 0);
  const sortie = new Uint8Array(total);
  let i = 0;
  for (const m of morceaux) {
    sortie.set(m, i);
    i += m.length;
  }
  return sortie;
}

/** Un élément complet : étiquette, longueur, contenu. */
export function tlv(tag: number, contenu: Uint8Array): Uint8Array {
  return concat(Uint8Array.from([tag]), longueur(contenu.length), contenu);
}

export function sequence(...elements: Uint8Array[]): Uint8Array {
  return tlv(TAG.SEQUENCE, concat(...elements));
}

export function set(...elements: Uint8Array[]): Uint8Array {
  return tlv(TAG.SET, concat(...elements));
}

export function octetString(contenu: Uint8Array): Uint8Array {
  return tlv(TAG.OCTET_STRING, contenu);
}

export function nul(): Uint8Array {
  return Uint8Array.from([TAG.NULL, 0x00]);
}

/**
 * Un entier DER.
 *
 * Le bit de poids fort porte le signe : un entier positif dont le premier
 * octet dépasse 0x7f prend un zéro devant. L'oublier produit un nombre négatif
 * que le destinataire lira comme tel.
 */
export function integer(valeur: number | Uint8Array): Uint8Array {
  if (typeof valeur === "number") {
    if (valeur === 0) return tlv(TAG.INTEGER, Uint8Array.from([0]));
    const octets: number[] = [];
    let reste = valeur;
    while (reste > 0) {
      octets.unshift(reste & 0xff);
      reste = Math.floor(reste / 256);
    }
    if (octets[0] >= 0x80) octets.unshift(0);
    return tlv(TAG.INTEGER, Uint8Array.from(octets));
  }
  const brut = valeur.length === 0 ? Uint8Array.from([0]) : valeur;
  return tlv(TAG.INTEGER, brut[0] >= 0x80 ? concat(Uint8Array.from([0]), brut) : brut);
}

/** Un identifiant d'objet, depuis sa forme pointée. */
export function oid(pointe: string): Uint8Array {
  const noeuds = pointe.split(".").map((n) => Number.parseInt(n, 10));
  if (noeuds.length < 2 || noeuds.some((n) => !Number.isInteger(n) || n < 0)) {
    throw new Error(`identifiant d'objet invalide : ${pointe}`);
  }
  const octets: number[] = [noeuds[0] * 40 + noeuds[1]];
  for (const noeud of noeuds.slice(2)) {
    // Base 128, bit de poids fort à 1 sur tous les octets sauf le dernier.
    const pile: number[] = [noeud & 0x7f];
    let reste = Math.floor(noeud / 128);
    while (reste > 0) {
      pile.unshift((reste & 0x7f) | 0x80);
      reste = Math.floor(reste / 128);
    }
    octets.push(...pile);
  }
  return tlv(TAG.OID, Uint8Array.from(octets));
}

/** Un marqueur de contexte explicite, `[n] EXPLICIT`. */
export function contexteExplicite(n: number, contenu: Uint8Array): Uint8Array {
  return tlv(0xa0 | n, contenu);
}

/** Un marqueur de contexte implicite primitif, `[n] IMPLICIT`. */
export function contexteImplicite(n: number, contenu: Uint8Array): Uint8Array {
  return tlv(0x80 | n, contenu);
}

// --- Lecture ----------------------------------------------------------------

export interface Element {
  readonly tag: number;
  /** Le contenu seul, sans étiquette ni longueur. */
  readonly valeur: Uint8Array;
  /** L'élément entier, tel qu'il figurait dans la source. */
  readonly brut: Uint8Array;
  /** Position, dans la source, de l'octet qui suit cet élément. */
  readonly fin: number;
}

/** Lit l'élément qui commence à `offset`. */
export function lire(source: Uint8Array, offset = 0): Element {
  if (offset + 2 > source.length) {
    throw new Error("DER tronqué : il n'y a pas d'étiquette lisible ici.");
  }
  const tag = source[offset];
  let i = offset + 1;
  let taille = source[i++];

  if (taille & 0x80) {
    const n = taille & 0x7f;
    if (n === 0) {
      // La forme indéfinie est interdite en DER. La refuser vaut mieux que de
      // chercher un terminateur qui ne devrait pas être là.
      throw new Error("DER invalide : longueur en forme indéfinie.");
    }
    if (i + n > source.length) throw new Error("DER tronqué : longueur illisible.");
    taille = 0;
    for (let k = 0; k < n; k++) taille = taille * 256 + source[i++];
  }

  if (i + taille > source.length) {
    throw new Error(
      `DER tronqué : l'élément annonce ${taille} octets, il n'en reste que ${source.length - i}.`,
    );
  }
  return {
    tag,
    valeur: source.subarray(i, i + taille),
    brut: source.subarray(offset, i + taille),
    fin: i + taille,
  };
}

/** Les éléments contenus dans une séquence ou un ensemble. */
export function enfants(element: Element): Element[] {
  const sortie: Element[] = [];
  let i = 0;
  while (i < element.valeur.length) {
    const e = lire(element.valeur, i);
    sortie.push(e);
    i = e.fin;
  }
  return sortie;
}

/** L'identifiant d'objet d'un élément, en forme pointée. */
export function lireOid(element: Element): string {
  if (element.tag !== TAG.OID) throw new Error("cet élément n'est pas un identifiant d'objet");
  const v = element.valeur;
  if (v.length === 0) throw new Error("identifiant d'objet vide");
  const noeuds: number[] = [Math.floor(v[0] / 40), v[0] % 40];
  let courant = 0;
  for (let i = 1; i < v.length; i++) {
    courant = courant * 128 + (v[i] & 0x7f);
    if ((v[i] & 0x80) === 0) {
      noeuds.push(courant);
      courant = 0;
    }
  }
  return noeuds.join(".");
}

/** Un entier lu comme chaîne hexadécimale majuscule, sans zéros de tête. */
export function lireEntierHex(element: Element): string {
  let v = element.valeur;
  let i = 0;
  while (i < v.length - 1 && v[i] === 0) i++;
  v = v.subarray(i);
  return [...v].map((o) => o.toString(16).padStart(2, "0")).join("").toUpperCase();
}

/** Une date DER, forme UTCTime ou GeneralizedTime. */
export function lireDate(element: Element): Date {
  const texte = new TextDecoder().decode(element.valeur);
  if (element.tag === TAG.UTC_TIME) {
    // AAMMJJHHMMSSZ. Le siècle suit la convention RFC 5280 : 50 et au-delà
    // désignent les années 1900.
    const an = Number.parseInt(texte.slice(0, 2), 10);
    const annee = an >= 50 ? 1900 + an : 2000 + an;
    return dateDepuis(annee, texte.slice(2));
  }
  if (element.tag === TAG.GENERALIZED_TIME) {
    return dateDepuis(Number.parseInt(texte.slice(0, 4), 10), texte.slice(4));
  }
  throw new Error("cet élément n'est pas une date");
}

function dateDepuis(annee: number, reste: string): Date {
  const n = (i: number, l: number) => Number.parseInt(reste.slice(i, i + l), 10);
  return new Date(Date.UTC(annee, n(0, 2) - 1, n(2, 2), n(4, 2), n(6, 2), n(8, 2) || 0));
}

/** Une chaîne DER, quelle que soit sa forme. */
export function lireTexte(element: Element): string {
  return new TextDecoder().decode(element.valeur);
}

// --- Confort ----------------------------------------------------------------

export function hex(octets: Uint8Array): string {
  return [...octets].map((o) => o.toString(16).padStart(2, "0")).join("");
}

/** Des octets depuis leur forme base 64. Le DER traverse le JSON ainsi. */
export function depuisBase64(base64: string): Uint8Array {
  const binaire = atob(base64.replace(/\s+/g, ""));
  const sortie = new Uint8Array(binaire.length);
  for (let i = 0; i < binaire.length; i++) sortie[i] = binaire.charCodeAt(i);
  return sortie;
}

/** Le corps d'un fichier PEM, décodé. Accepte plusieurs blocs, rend le premier. */
export function depuisPem(pem: string, etiquette?: string): Uint8Array {
  const motif = etiquette
    ? new RegExp(`-----BEGIN ${etiquette}-----([\\s\\S]*?)-----END ${etiquette}-----`)
    : /-----BEGIN [^-]+-----([\s\S]*?)-----END [^-]+-----/;
  const trouve = pem.match(motif);
  if (!trouve) throw new Error("aucun bloc PEM trouvé");
  const base64 = trouve[1].replace(/\s+/g, "");
  const binaire = atob(base64);
  const sortie = new Uint8Array(binaire.length);
  for (let i = 0; i < binaire.length; i++) sortie[i] = binaire.charCodeAt(i);
  return sortie;
}
