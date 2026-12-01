// =============================================================================
// LDAP — lire UN attribut d'UNE entrée de l'annuaire de l'IGC OSI.
//
// POURQUOI CE FICHIER EXISTE
//
// VALID-PTV-001 v1.06 ouvre la campagne par deux tests d'annuaire : § 5.5,
// acquérir le certificat d'une BAL (`userCertificate`), et § 5.6, télécharger la
// liste de révocation de l'AC de test (`certificateRevocationList`). ETS-DT-001
// § 6.2.2 et § 6.2.3 décrivent les mêmes requêtes en production. TSF n'avait
// aucun client LDAP : le certificat ne pouvait entrer qu'à la main.
//
// CE QUE CE CLIENT FAIT, ET RIEN D'AUTRE
//
// Exactement ce que fait `ldapsearch -x -H ldap://… -b <DN> -s base` :
//
//   1. un bind simple anonyme, LDAPv3 (RFC 4511 § 4.2) ;
//   2. une recherche de portée `baseObject` sur le DN du plan, filtre
//      `(objectClass=*)`, un seul attribut demandé (§ 4.5.1) ;
//   3. un unbind (§ 4.3).
//
// Pas de TLS, pas de SASL, pas de pagination, pas de référence suivie : les
// documents ne décrivent qu'un accès `ldap://` anonyme à une entrée connue.
// Ajouter le reste reviendrait à deviner une configuration que personne n'a
// décrite. Ce que le serveur renvoie d'inattendu est refusé, nommément.
//
// LE RÉSEAU EST INJECTÉ
//
// `ouvrirTcp` est la seule ligne propre à Deno. Les tests passent la leur, qui
// parle à un faux annuaire local : l'encodage BER, le découpage des messages et
// la lecture des réponses s'éprouvent ainsi hors ligne, sous Node.
// =============================================================================

import { concat, enfants, type Element, integer, lire, lireTexte, sequence, TAG, tlv } from "./der.ts";

/** Ce qu'il faut au client pour parler : des octets dans les deux sens. */
export interface ConnexionOctets {
  ecrire(octets: Uint8Array): Promise<void>;
  /** Les octets suivants, ou `null` quand le serveur a fermé. */
  lire(): Promise<Uint8Array | null>;
  fermer(): void;
}

export type OuvrirConnexion = (hote: string, port: number) => Promise<ConnexionOctets>;

/** La connexion TCP réelle, sous Deno. */
export const ouvrirTcp: OuvrirConnexion = async (hote, port) => {
  const conn = await Deno.connect({ hostname: hote, port });
  const tampon = new Uint8Array(64 * 1024);
  return {
    async ecrire(octets) {
      let ecrits = 0;
      while (ecrits < octets.length) ecrits += await conn.write(octets.subarray(ecrits));
    },
    async lire() {
      const n = await conn.read(tampon);
      return n === null ? null : tampon.slice(0, n);
    },
    fermer() {
      try {
        conn.close();
      } catch {
        // Déjà fermée : c'est l'état voulu.
      }
    },
  };
};

export interface DemandeLdap {
  readonly hote: string;
  readonly port: number;
  /** Le DN de l'entrée, tel que le plan l'écrit. */
  readonly dn: string;
  /** L'attribut demandé : `userCertificate`, `certificateRevocationList`… */
  readonly attribut: string;
  /** Délai total, connexion comprise. 30 s par défaut. */
  readonly delaiMs?: number;
}

export interface ResultatLdap {
  /** Le DN que le serveur a rendu pour l'entrée. */
  readonly dn: string;
  /** Le nom d'attribut tel que le serveur l'a écrit — `userCertificate;binary`, par exemple. */
  readonly attribut: string;
  /** Les valeurs, octets bruts : un certificat ou une liste en DER. */
  readonly valeurs: Uint8Array[];
}

/** Un refus du serveur, ou une réponse qu'on ne sait pas lire. Jamais une valeur devinée. */
export class ErreurLdap extends Error {
  readonly code: string;
  /** Le resultCode de RFC 4511 § 4.1.9, quand le serveur en a rendu un. */
  readonly resultCode: number | null;

  constructor(code: string, message: string, resultCode: number | null = null) {
    super(message);
    this.name = "ErreurLdap";
    this.code = code;
    this.resultCode = resultCode;
  }
}

// --- L'adresse de l'annuaire -------------------------------------------------

/**
 * `ldap://hote[:port]` → hôte et port.
 *
 * Le port par défaut, 389, est celui du schéma `ldap` (RFC 4516 § 2) : ce n'est
 * pas une supposition, c'est ce que tout client fait d'une URL sans port. Tout
 * autre schéma est refusé — aucun document ne décrit d'accès `ldaps`.
 */
export function adresseAnnuaire(url: string): { hote: string; port: number } {
  const trouve = url.trim().match(/^ldap:\/\/([^/:?#\s]+)(?::(\d{1,5}))?\/?$/i);
  if (!trouve) {
    throw new ErreurLdap(
      "adresse_invalide",
      `« ${url} » n'est pas une adresse ldap://hôte[:port]. Seul l'accès ldap:// est décrit par ETS-DT-001 § 6.2.2 et VALID-PTV-001 § 5.5.`,
    );
  }
  const port = trouve[2] ? Number.parseInt(trouve[2], 10) : 389;
  if (port < 1 || port > 65535) throw new ErreurLdap("adresse_invalide", `Port ${port} invalide.`);
  return { hote: trouve[1], port };
}

// --- Encodage des requêtes (RFC 4511 § 4) ------------------------------------

const texte = (s: string) => new TextEncoder().encode(s);
const chaine = (s: string) => tlv(TAG.OCTET_STRING, texte(s));
const enumere = (n: number) => tlv(0x0a, Uint8Array.from([n]));
const booleen = (b: boolean) => tlv(0x01, Uint8Array.from([b ? 0xff : 0x00]));

/** LDAPMessage ::= SEQUENCE { messageID, protocolOp } */
function message(id: number, operation: Uint8Array): Uint8Array {
  return sequence(integer(id), operation);
}

/** BindRequest [APPLICATION 0] : version 3, nom vide, authentification simple vide. */
export function requeteBind(id: number): Uint8Array {
  return message(id, tlv(0x60, concat(integer(3), chaine(""), tlv(0x80, new Uint8Array(0)))));
}

/** SearchRequest [APPLICATION 3], portée baseObject, filtre (objectClass=*), un attribut. */
export function requeteRecherche(id: number, dn: string, attribut: string, delaiSecondes: number): Uint8Array {
  return message(
    id,
    tlv(
      0x63,
      concat(
        chaine(dn),
        enumere(0), // scope : baseObject — l'entrée désignée, rien d'autre
        enumere(0), // derefAliases : neverDerefAliases
        integer(1), // sizeLimit : une entrée au plus, c'est tout ce qu'une base peut rendre
        integer(delaiSecondes), // timeLimit, côté serveur
        booleen(false), // typesOnly : on veut les valeurs
        tlv(0x87, texte("objectClass")), // Filter present [7]
        sequence(chaine(attribut)),
      ),
    ),
  );
}

/** UnbindRequest [APPLICATION 2] : NULL. */
export function requeteUnbind(id: number): Uint8Array {
  return message(id, Uint8Array.from([0x42, 0x00]));
}

// --- Lecture des réponses ----------------------------------------------------

const OP = {
  BIND_RESPONSE: 0x61,
  SEARCH_ENTRY: 0x64,
  SEARCH_DONE: 0x65,
  SEARCH_REFERENCE: 0x73,
  EXTENDED_RESPONSE: 0x78,
} as const;

/**
 * Taille totale du premier élément BER du tampon, s'il y est entier.
 *
 * Les serveurs écrivent souvent des longueurs longues non minimales (`84 00 00
 * 01 2c`) : c'est du BER valide, que la lecture accepte. La forme indéfinie,
 * elle, est interdite par RFC 4511 § 5.1.
 */
function tailleSiComplet(t: Uint8Array): number | null {
  if (t.length < 2) return null;
  let i = 1;
  let taille = t[i++];
  if (taille & 0x80) {
    const n = taille & 0x7f;
    if (n === 0) throw new ErreurLdap("reponse_illisible", "Longueur BER en forme indéfinie : interdite par RFC 4511 § 5.1.");
    if (n > 4) throw new ErreurLdap("reponse_illisible", `Longueur BER sur ${n} octets : message démesuré.`);
    if (t.length < i + n) return null;
    taille = 0;
    for (let k = 0; k < n; k++) taille = taille * 256 + t[i++];
  }
  return t.length >= i + taille ? i + taille : null;
}

/** Découpe le flux d'octets en messages LDAP entiers. */
class LecteurMessages {
  readonly #conn: ConnexionOctets;
  #tampon: Uint8Array = new Uint8Array(0);

  constructor(conn: ConnexionOctets) {
    this.#conn = conn;
  }

  async suivant(): Promise<{ id: number; operation: Element }> {
    for (;;) {
      const taille = tailleSiComplet(this.#tampon);
      if (taille !== null) {
        const brut = this.#tampon.slice(0, taille);
        this.#tampon = this.#tampon.slice(taille);
        return decoderMessage(brut);
      }
      const recus = await this.#conn.lire();
      if (recus === null) {
        throw new ErreurLdap("connexion_fermee", "L'annuaire a fermé la connexion avant la fin de la réponse.");
      }
      this.#tampon = concat(this.#tampon, recus);
    }
  }
}

function entier(element: Element): number {
  let n = 0;
  for (const o of element.valeur) n = n * 256 + o;
  return n;
}

function decoderMessage(brut: Uint8Array): { id: number; operation: Element } {
  try {
    const racine = lire(brut);
    const [id, operation] = enfants(racine);
    if (racine.tag !== TAG.SEQUENCE || id?.tag !== TAG.INTEGER || !operation) throw new Error("structure");
    return { id: entier(id), operation };
  } catch {
    throw new ErreurLdap("reponse_illisible", "La réponse de l'annuaire n'est pas un LDAPMessage lisible.");
  }
}

/** LDAPResult : resultCode, matchedDN, diagnosticMessage. */
function resultat(operation: Element): { code: number; diagnostic: string } {
  const [code, , diagnostic] = enfants(operation);
  return { code: entier(code), diagnostic: diagnostic ? lireTexte(diagnostic) : "" };
}

/** Deux noms d'attribut désignent-ils le même, options (`;binary`) et casse mises à part ? */
function memeAttribut(a: string, b: string): boolean {
  return a.split(";")[0].toLowerCase() === b.split(";")[0].toLowerCase();
}

// --- Le dialogue -------------------------------------------------------------

/**
 * Lit un attribut d'une entrée.
 *
 * Rend les valeurs, ou lève une `ErreurLdap` qui dit ce qui manque : entrée
 * absente (resultCode 32), attribut absent, bind refusé, délai dépassé. Ne rend
 * jamais un résultat partiel.
 */
export async function rechercherAttribut(
  demande: DemandeLdap,
  ouvrir: OuvrirConnexion = ouvrirTcp,
): Promise<ResultatLdap> {
  const delai = demande.delaiMs ?? 30_000;
  // Un porteur plutôt qu'une variable : la connexion s'ouvre dans le dialogue
  // et se ferme depuis le délai, deux fermetures qui doivent voir la même.
  const ouverte: { conn: ConnexionOctets | null } = { conn: null };
  let minuterie: ReturnType<typeof setTimeout> | undefined;

  const expiration = new Promise<never>((_, rejeter) => {
    minuterie = setTimeout(() => {
      ouverte.conn?.fermer();
      rejeter(new ErreurLdap(
        "delai_depasse",
        `L'annuaire ${demande.hote}:${demande.port} n'a pas répondu en ${delai} ms.`,
      ));
    }, delai);
  });

  const dialogue = (async (): Promise<ResultatLdap> => {
    const conn = await ouvrir(demande.hote, demande.port);
    ouverte.conn = conn;
    const lecteur = new LecteurMessages(conn);

    // 1. Bind anonyme.
    await conn.ecrire(requeteBind(1));
    const bind = await lecteur.suivant();
    if (bind.operation.tag !== OP.BIND_RESPONSE) {
      throw new ErreurLdap("reponse_illisible", "L'annuaire n'a pas répondu au bind par un BindResponse.");
    }
    const b = resultat(bind.operation);
    if (b.code !== 0) {
      throw new ErreurLdap(
        "bind_refuse",
        `Bind anonyme refusé (resultCode ${b.code})${b.diagnostic ? ` : ${b.diagnostic}` : ""}.`,
        b.code,
      );
    }

    // 2. La recherche.
    await conn.ecrire(requeteRecherche(2, demande.dn, demande.attribut, Math.max(1, Math.ceil(delai / 1000))));
    const entrees: Array<{ dn: string; attributs: Array<{ type: string; valeurs: Uint8Array[] }> }> = [];
    for (;;) {
      const m = await lecteur.suivant();
      if (m.id === 0 && m.operation.tag === OP.EXTENDED_RESPONSE) {
        // Notice of Disconnection (RFC 4511 § 4.4.1) : le serveur s'en va.
        const r = resultat(m.operation);
        throw new ErreurLdap("connexion_fermee", `L'annuaire a mis fin à la session : ${r.diagnostic || `resultCode ${r.code}`}.`, r.code);
      }
      if (m.id !== 2) continue;
      if (m.operation.tag === OP.SEARCH_ENTRY) {
        const [nom, liste] = enfants(m.operation);
        entrees.push({
          dn: lireTexte(nom),
          attributs: (liste ? enfants(liste) : []).map((pa) => {
            const [type, valeurs] = enfants(pa);
            return { type: lireTexte(type), valeurs: valeurs ? enfants(valeurs).map((v) => v.valeur.slice()) : [] };
          }),
        });
        continue;
      }
      if (m.operation.tag === OP.SEARCH_REFERENCE) continue; // une base n'a pas à en rendre ; on ne les suit pas
      if (m.operation.tag === OP.SEARCH_DONE) {
        const r = resultat(m.operation);
        if (r.code === 32) {
          throw new ErreurLdap("entree_absente", `L'annuaire ne connaît pas l'entrée « ${demande.dn} » (noSuchObject).`, 32);
        }
        if (r.code !== 0) {
          throw new ErreurLdap(
            "recherche_refusee",
            `Recherche refusée (resultCode ${r.code})${r.diagnostic ? ` : ${r.diagnostic}` : ""}.`,
            r.code,
          );
        }
        break;
      }
      throw new ErreurLdap("reponse_illisible", `Opération inattendue dans la réponse (étiquette 0x${m.operation.tag.toString(16)}).`);
    }

    // 3. Au revoir — sans attendre de réponse, il n'y en a pas.
    await conn.ecrire(requeteUnbind(3)).catch(() => {});

    const entree = entrees[0];
    if (!entree) throw new ErreurLdap("entree_absente", `Aucune entrée rendue pour « ${demande.dn} ».`);
    const attribut = entree.attributs.find((a) => memeAttribut(a.type, demande.attribut));
    if (!attribut || attribut.valeurs.length === 0) {
      const presents = entree.attributs.map((a) => a.type).join(", ") || "aucun";
      throw new ErreurLdap(
        "attribut_absent",
        `L'entrée « ${entree.dn} » ne porte pas d'attribut « ${demande.attribut} » (attributs rendus : ${presents}).`,
      );
    }
    return { dn: entree.dn, attribut: attribut.type, valeurs: attribut.valeurs };
  })();

  // Si le délai l'emporte, le dialogue échouera sur une connexion fermée : son
  // échec est alors attendu et ne doit pas remonter comme une erreur orpheline.
  dialogue.catch(() => {});

  try {
    return await Promise.race([dialogue, expiration]);
  } finally {
    clearTimeout(minuterie);
    ouverte.conn?.fermer();
  }
}
