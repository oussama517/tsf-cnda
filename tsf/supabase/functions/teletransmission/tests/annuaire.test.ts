// =============================================================================
// L'annuaire OSI — tests 5.5 et 5.6 de VALID-PTV-001 v1.06, hors ligne.
//
// POURQUOI CE TEST EXISTE
//
// Le client LDAP parle un protocole binaire à un serveur qu'on ne peut pas
// joindre d'ici. Il est donc éprouvé contre un FAUX ANNUAIRE, local, qui parle
// le vrai protocole sur une vraie socket : il décode nos requêtes avec le même
// lecteur DER, et répond comme le fait OpenLDAP — longueurs longues non
// minimales, attribut rendu sous « userCertificate;binary », réponse découpée
// en plusieurs écritures.
//
// Les certificats servis sont ceux de la PKI de laboratoire fabriquée par
// run_transport_tests.sh : jamais un certificat du GIE, jamais inventé.
// =============================================================================

import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import * as net from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, before, describe, it } from "node:test";

import { concat, depuisPem, enfants, integer, lire, lireTexte, sequence, TAG, tlv } from "../der.ts";
import {
  adresseAnnuaire,
  type ConnexionOctets,
  ErreurLdap,
  type OuvrirConnexion,
  rechercherAttribut,
  requeteBind,
  requeteRecherche,
} from "../ldap.ts";
import {
  acquerirCertificat,
  apercuAnnuaire,
  type BaseAnnuaire,
  type Controle,
  empreinteSha256,
  installerAutorite,
  PrerequisManquants,
  telechargerListeRevocation,
} from "../annuaire.ts";
import { depuisBytea } from "../db.ts";

const PKI = process.env.TSF_TEST_PKI;
if (!PKI) {
  throw new Error(
    "TSF_TEST_PKI n'est pas défini : lancez ces tests par supabase/scripts/run_transport_tests.sh, " +
      "qui fabrique la PKI de laboratoire.",
  );
}
const pem = (nom: string) => readFileSync(join(PKI!, nom), "utf8");
const derCert = (nom: string) => depuisPem(pem(`${nom}.crt`), "CERTIFICATE");
const DER_LCR = depuisPem(pem("lcr.pem"), "X509 CRL");

const BAL = "01996@996.01.rss.fr";
const DN_TEST = (bal: string) => `cn=${bal},ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=SESAM-VITALE,c=fr`;
const DN_LCR = "cn=AC-FACTURATION-TEST,ou=AC-FACTURATION-TEST,ou=AC-SESAM-VITALE-TEST-2034,o=sesam-vitale,c=fr";
const SUJET_LABO = { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" };

// -----------------------------------------------------------------------------
// Le faux annuaire.
// -----------------------------------------------------------------------------

/** Une longueur longue sur quatre octets, comme OpenLDAP l'écrit : du BER valide, non minimal. */
function tlvLong(tag: number, contenu: Uint8Array): Uint8Array {
  const n = contenu.length;
  return concat(Uint8Array.from([tag, 0x84, (n >>> 24) & 0xff, (n >>> 16) & 0xff, (n >>> 8) & 0xff, n & 0xff]), contenu);
}
const octets = (s: string) => new TextEncoder().encode(s);
const chaine = (s: string) => tlv(TAG.OCTET_STRING, octets(s));
const resultat = (code: number, diagnostic = "") =>
  concat(tlv(0x0a, Uint8Array.from([code])), chaine(""), chaine(diagnostic));

interface Comportement {
  entrees: Map<string, Record<string, Uint8Array[]>>;
  bindCode?: number;
  muet?: boolean;
  couperApresEntree?: boolean;
}

class FauxAnnuaire {
  readonly serveur: net.Server;
  port = 0;
  connexions = 0;
  comportement: Comportement = { entrees: new Map() };
  requetes: Array<{ dn: string; attributs: string[]; portee: number; filtre: number }> = [];

  constructor() {
    this.serveur = net.createServer((socket) => {
      this.connexions++;
      let tampon = new Uint8Array(0);
      socket.on("data", async (d) => {
        tampon = concat(tampon, new Uint8Array(d));
        for (;;) {
          let message;
          try {
            message = lire(tampon);
          } catch {
            return; // incomplet : on attend la suite
          }
          tampon = tampon.slice(message.fin);
          await this.#repondre(socket, message);
        }
      });
      socket.on("error", () => {});
    });
  }

  async demarrer(): Promise<void> {
    await new Promise<void>((r) => this.serveur.listen(0, "127.0.0.1", () => r()));
    this.port = (this.serveur.address() as net.AddressInfo).port;
  }

  arreter(): Promise<void> {
    return new Promise((r) => this.serveur.close(() => r()));
  }

  async #envoyer(socket: net.Socket, id: number, operation: Uint8Array): Promise<void> {
    const message = tlvLong(TAG.SEQUENCE, concat(integer(id), operation));
    // Découpé en trois écritures : la lecture doit recoller les morceaux.
    const tiers = Math.ceil(message.length / 3);
    for (let i = 0; i < message.length; i += tiers) {
      socket.write(message.subarray(i, i + tiers));
      await new Promise((r) => setTimeout(r, 2));
    }
  }

  async #repondre(socket: net.Socket, message: ReturnType<typeof lire>): Promise<void> {
    if (this.comportement.muet) return;
    const [idEl, op] = enfants(message);
    const id = idEl.valeur[0];
    if (op.tag === 0x60) {
      await this.#envoyer(socket, id, tlvLong(0x61, resultat(this.comportement.bindCode ?? 0, "bind")));
      return;
    }
    if (op.tag === 0x42) {
      socket.end();
      return;
    }
    if (op.tag === 0x63) {
      const champs = enfants(op);
      const dn = lireTexte(champs[0]);
      const attributs = enfants(champs[7]).map((a) => lireTexte(a));
      this.requetes.push({ dn, attributs, portee: champs[1].valeur[0], filtre: champs[6].tag });
      const entree = [...this.comportement.entrees].find(([cle]) => cle.toLowerCase() === dn.toLowerCase());
      if (!entree) {
        await this.#envoyer(socket, id, tlvLong(0x65, resultat(32, "no such object")));
        return;
      }
      const demandes = attributs.map((a) => a.split(";")[0].toLowerCase());
      const rendus = Object.entries(entree[1]).filter(([type]) => demandes.includes(type.split(";")[0].toLowerCase()));
      await this.#envoyer(
        socket,
        id,
        tlvLong(0x64, concat(
          chaine(entree[0]),
          tlvLong(TAG.SEQUENCE, concat(...rendus.map(([type, valeurs]) =>
            sequence(chaine(type), tlvLong(TAG.SET, concat(...valeurs.map((v) => tlvLong(TAG.OCTET_STRING, v)))))
          ))),
        )),
      );
      if (this.comportement.couperApresEntree) {
        socket.destroy();
        return;
      }
      await this.#envoyer(socket, id, tlvLong(0x65, resultat(0)));
    }
  }
}

/** Une connexion TCP sous Node, à la forme qu'attend le client. */
const ouvrirNode: OuvrirConnexion = (hote, port) =>
  new Promise((resolve, reject) => {
    const socket = net.connect({ host: hote, port }, () => {
      const file: Uint8Array[] = [];
      let attente: ((v: Uint8Array | null) => void) | null = null;
      let fini = false;
      const livrer = (v: Uint8Array | null) => {
        if (attente) {
          const a = attente;
          attente = null;
          a(v);
        } else if (v) file.push(v);
      };
      socket.on("data", (d) => livrer(new Uint8Array(d)));
      socket.on("close", () => {
        fini = true;
        livrer(null);
      });
      const conn: ConnexionOctets = {
        ecrire: (o) => new Promise((res, rej) => socket.write(o, (e) => (e ? rej(e) : res()))),
        lire: () =>
          file.length > 0
            ? Promise.resolve(file.shift()!)
            : fini
            ? Promise.resolve(null)
            : new Promise((r) => (attente = r)),
        fermer: () => socket.destroy(),
      };
      resolve(conn);
    });
    socket.on("error", reject);
  });

const annuaire = new FauxAnnuaire();
before(() => annuaire.demarrer());
after(() => annuaire.arreter());

// -----------------------------------------------------------------------------
// Le protocole.
// -----------------------------------------------------------------------------

describe("Les requêtes LDAPv3 (RFC 4511)", () => {
  it("un bind anonyme s'encode octet pour octet", () => {
    // 30 0c | 02 01 01 | 60 07 | 02 01 03 | 04 00 | 80 00
    assert.deepEqual(
      [...requeteBind(1)],
      [0x30, 0x0c, 0x02, 0x01, 0x01, 0x60, 0x07, 0x02, 0x01, 0x03, 0x04, 0x00, 0x80, 0x00],
    );
  });

  it("la recherche porte sur l'entrée seule, filtre (objectClass=*), un attribut", () => {
    const [, op] = enfants(lire(requeteRecherche(2, DN_LCR, "certificateRevocationList", 30)));
    assert.equal(op.tag, 0x63);
    const champs = enfants(op);
    assert.equal(lireTexte(champs[0]), DN_LCR);
    assert.equal(champs[1].valeur[0], 0, "scope baseObject");
    assert.equal(champs[6].tag, 0x87, "filtre « present »");
    assert.equal(lireTexte(champs[6]), "objectClass");
    assert.deepEqual(enfants(champs[7]).map(lireTexte), ["certificateRevocationList"]);
  });

  it("l'adresse ldap:// prend le port 389 du schéma, et rien d'autre ne passe", () => {
    assert.deepEqual(adresseAnnuaire("ldap://annuaire.sesam-vitale.fr"), { hote: "annuaire.sesam-vitale.fr", port: 389 });
    assert.deepEqual(adresseAnnuaire("ldap://127.0.0.1:1389/"), { hote: "127.0.0.1", port: 1389 });
    assert.throws(() => adresseAnnuaire("ldaps://annuaire.sesam-vitale.fr"), /ldap:\/\//);
    assert.throws(() => adresseAnnuaire("http://annuaire.sesam-vitale.fr"), ErreurLdap);
  });
});

describe("Le dialogue avec l'annuaire", () => {
  it("rend le certificat, même quand le serveur écrit « userCertificate;binary »", async () => {
    const cert = derCert("destinataire");
    annuaire.comportement = { entrees: new Map([[DN_TEST(BAL), { "userCertificate;binary": [cert] }]]) };
    const r = await rechercherAttribut(
      { hote: "127.0.0.1", port: annuaire.port, dn: DN_TEST(BAL), attribut: "userCertificate" },
      ouvrirNode,
    );
    assert.equal(r.attribut, "userCertificate;binary");
    assert.equal(r.valeurs.length, 1);
    assert.deepEqual([...r.valeurs[0]], [...cert], "le DER arrive intact, octet pour octet");
    const derniere = annuaire.requetes.at(-1)!;
    assert.equal(derniere.portee, 0);
    assert.deepEqual(derniere.attributs, ["userCertificate"]);
  });

  it("une entrée inconnue est un refus nommé (noSuchObject, 32)", async () => {
    annuaire.comportement = { entrees: new Map() };
    await assert.rejects(
      rechercherAttribut({ hote: "127.0.0.1", port: annuaire.port, dn: DN_TEST(BAL), attribut: "userCertificate" }, ouvrirNode),
      (e: unknown) => e instanceof ErreurLdap && e.code === "entree_absente" && e.resultCode === 32,
    );
  });

  it("une entrée sans l'attribut demandé n'est pas un succès vide", async () => {
    annuaire.comportement = { entrees: new Map([[DN_TEST(BAL), { mail: [octets(BAL)] }]]) };
    await assert.rejects(
      rechercherAttribut({ hote: "127.0.0.1", port: annuaire.port, dn: DN_TEST(BAL), attribut: "userCertificate" }, ouvrirNode),
      (e: unknown) => e instanceof ErreurLdap && e.code === "attribut_absent",
    );
  });

  it("un bind refusé s'arrête là", async () => {
    annuaire.comportement = { entrees: new Map(), bindCode: 49 };
    await assert.rejects(
      rechercherAttribut({ hote: "127.0.0.1", port: annuaire.port, dn: DN_LCR, attribut: "certificateRevocationList" }, ouvrirNode),
      (e: unknown) => e instanceof ErreurLdap && e.code === "bind_refuse" && e.resultCode === 49,
    );
  });

  it("une connexion coupée au milieu de la réponse ne rend rien de partiel", async () => {
    annuaire.comportement = {
      entrees: new Map([[DN_LCR, { certificateRevocationList: [DER_LCR] }]]),
      couperApresEntree: true,
    };
    await assert.rejects(
      rechercherAttribut({ hote: "127.0.0.1", port: annuaire.port, dn: DN_LCR, attribut: "certificateRevocationList" }, ouvrirNode),
      (e: unknown) => e instanceof ErreurLdap && e.code === "connexion_fermee",
    );
  });

  it("un annuaire muet déclenche le délai, sans rester pendu", async () => {
    annuaire.comportement = { entrees: new Map(), muet: true };
    await assert.rejects(
      rechercherAttribut(
        { hote: "127.0.0.1", port: annuaire.port, dn: DN_LCR, attribut: "certificateRevocationList", delaiMs: 150 },
        ouvrirNode,
      ),
      (e: unknown) => e instanceof ErreurLdap && e.code === "delai_depasse",
    );
  });
});

// -----------------------------------------------------------------------------
// Les tests 5.5 et 5.6, sur une base doublée.
// -----------------------------------------------------------------------------

function baseDoublee(options: {
  controles?: Controle[];
  autorites?: string[];
  derAutorites?: Uint8Array[];
  lcr?: Uint8Array | null;
  installes?: Array<{ bal: string; serial: string; fingerprint: string }>;
} = {}) {
  const journal = {
    certificats: [] as Array<Record<string, unknown>>,
    listes: [] as Array<Record<string, unknown>>,
    executions: [] as Array<Record<string, unknown>>,
  };
  const base: BaseAnnuaire = {
    controlesCampagne: () =>
      Promise.resolve(options.controles ?? [
        { controle: "profil_campagne", categorie: "local", ok: true, detail: "" },
        { controle: "autorites_installees", categorie: "externe", ok: true, detail: "" },
      ]),
    pointAnnuaire: (_env, usage) =>
      Promise.resolve(usage === "certificat"
        ? { id: "validation_certificat", host: `ldap://127.0.0.1:${annuaire.port}`, dn_template: DN_TEST("{bal}"), attribute: "userCertificate", source: "VALID-PTV-001 v1.06 § 5.5" }
        : { id: "validation_revocation", host: `ldap://127.0.0.1:${annuaire.port}`, dn_template: DN_LCR, attribute: "certificateRevocationList", source: "VALID-PTV-001 v1.06 § 5.6" }),
    estBalFrontalVl: (bal) => Promise.resolve(["01996@996.01.rss.fr", "02997@997.02.rss.fr"].includes(bal)),
    autoritesInstallees: () =>
      Promise.resolve(options.derAutorites ?? (options.autorites ?? ["racine", "intermediaire"]).map(derCert)),
    listeRevocationInstallee: () => Promise.resolve(options.lcr === undefined ? null : options.lcr),
    certificatsDestinataires: () => Promise.resolve(options.installes ?? []),
    importerCertificatGie: (p) => {
      journal.certificats.push(p as unknown as Record<string, unknown>);
      return Promise.resolve({});
    },
    importerListeRevocation: (p) => {
      journal.listes.push(p as unknown as Record<string, unknown>);
      return Promise.resolve({});
    },
    consignerExecutionAnnuaire: (p) => {
      journal.executions.push(p as unknown as Record<string, unknown>);
      return Promise.resolve(`execution-${journal.executions.length}`);
    },
  };
  return { base, journal };
}

const serieOpenssl = (nom: string) =>
  execFileSync("openssl", ["x509", "-in", join(PKI!, `${nom}.crt`), "-noout", "-serial"], { encoding: "utf8" })
    .trim().replace(/^serial=/, "").toUpperCase();

describe("§ 5.5 — acquisition d'un certificat", () => {
  it("sans prérequis, n'ouvre aucune connexion et ne consigne rien", async () => {
    const { base, journal } = baseDoublee({
      controles: [{ controle: "autorites_installees", categorie: "externe", ok: false, detail: "AC absentes" }],
    });
    const avant = annuaire.connexions;
    await assert.rejects(acquerirCertificat(base, BAL, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode }), PrerequisManquants);
    assert.equal(annuaire.connexions, avant, "aucune connexion ne doit avoir été ouverte");
    assert.equal(journal.executions.length, 0);
  });

  it("refuse une BAL qui n'est pas celle du plan", async () => {
    const { base } = baseDoublee();
    await assert.rejects(
      acquerirCertificat(base, "01348@348.01.rss.fr", { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode }),
      (e: unknown) => e instanceof PrerequisManquants && e.manquants.some((c) => c.controle === "bal_du_plan"),
    );
  });

  it("avant le test 5.6, stocke un certificat conforme et reporte le seul critère « non révoqué »", async () => {
    const cert = derCert("destinataire");
    annuaire.comportement = { entrees: new Map([[DN_TEST(BAL), { "userCertificate;binary": [cert] }]]) };
    const { base, journal } = baseDoublee({ lcr: null });

    const r = await acquerirCertificat(base, BAL, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode });

    assert.equal(r.conforme, true);
    assert.equal(journal.certificats.length, 1, "le certificat conforme est importé");
    assert.equal(journal.certificats[0].role, "destinataire");
    assert.equal(journal.certificats[0].environnement, "VALIDATION");
    assert.equal(journal.certificats[0].bal, BAL);
    assert.equal(journal.certificats[0].serie, serieOpenssl("destinataire"));
    assert.match(String(journal.certificats[0].sujet), /OU=AC-FACTURATION-LOCALE/);
    assert.ok(r.valeurs[0].constats.some((c) => c.includes("à établir par le test 5.6")));

    // L'empreinte est celle qu'OpenSSL calcule : la preuve croisée avec ldapsearch en dépend.
    const openssl = execFileSync("openssl", ["x509", "-in", join(PKI!, "destinataire.crt"), "-noout", "-fingerprint", "-sha256"], { encoding: "utf8" })
      .trim().split("=")[1];
    assert.equal(r.empreinte, openssl);

    assert.equal(journal.executions.length, 1);
    assert.equal(journal.executions[0].test, "ANNUAIRE_CERTIFICAT");
    assert.equal(journal.executions[0].dn, DN_TEST(BAL));
    assert.equal(journal.executions[0].conforme, true);
  });

  it("avec la liste installée, un certificat révoqué n'est ni retenu ni importé", async () => {
    annuaire.comportement = { entrees: new Map([[DN_TEST(BAL), { userCertificate: [derCert("revoque")] }]]) };
    const { base, journal } = baseDoublee({ lcr: DER_LCR });
    const r = await acquerirCertificat(base, BAL, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode });
    assert.equal(r.conforme, false);
    assert.equal(journal.certificats.length, 0);
    assert.ok(r.valeurs[0].constats.some((c) => c.startsWith("non_revoque")));
    assert.equal(journal.executions[0].conforme, false, "l'échec est consigné, lui aussi");
  });

  it("un sujet non conforme à la configuration est refusé", async () => {
    annuaire.comportement = { entrees: new Map([[DN_TEST(BAL), { userCertificate: [derCert("destinataire")] }]]) };
    const { base, journal } = baseDoublee({ lcr: DER_LCR });
    const r = await acquerirCertificat(base, BAL, {
      sujetAttendu: { O: "SESAM-VITALE-TEST-2034" },
      ouvrir: ouvrirNode,
    });
    assert.equal(r.conforme, false);
    assert.equal(journal.certificats.length, 0);
    assert.ok(r.valeurs[0].constats.some((c) => c.startsWith("objet_du_certificat")));
  });

  it("l'aperçu donne la commande ldapsearch de la preuve croisée, sans rien ouvrir", async () => {
    const { base } = baseDoublee();
    const avant = annuaire.connexions;
    const a = await apercuAnnuaire(base, "ANNUAIRE_CERTIFICAT", "02997@997.02.rss.fr");
    assert.equal(annuaire.connexions, avant);
    assert.equal(a.dn, DN_TEST("02997@997.02.rss.fr"));
    assert.equal(a.executable, true);
    assert.match(a.commandeLdapsearch, /-s base '\(objectClass=\*\)' userCertificate$/);
  });
});

describe("§ 5.6 — la liste de révocation", () => {
  it("vérifie la signature de l'AC, installe la liste, et établit « non révoqué » pour les certificats installés", async () => {
    annuaire.comportement = { entrees: new Map([[DN_LCR, { "certificateRevocationList;binary": [DER_LCR] }]]) };
    const { base, journal } = baseDoublee({
      installes: [
        { bal: BAL, serial: serieOpenssl("destinataire"), fingerprint: "" },
        { bal: "02997@997.02.rss.fr", serial: serieOpenssl("revoque"), fingerprint: "" },
      ],
    });

    const r = await telechargerListeRevocation(base, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode });

    assert.equal(r.conforme, true);
    assert.equal(journal.listes.length, 1);
    assert.deepEqual(journal.listes[0].series, [serieOpenssl("revoque")]);
    assert.match(String(journal.listes[0].emetteur), /CN=AC FACTURATION LOCALE/);
    const constats = r.valeurs[0].constats.join("\n");
    assert.match(constats, new RegExp(`${BAL} .*non révoqué — critère du § 5.5 établi`));
    assert.match(constats, /02997@997\.02\.rss\.fr .*RÉVOQUÉ/);
    assert.equal(journal.executions[0].test, "ANNUAIRE_LCR");
    assert.equal(journal.executions[0].dn, DN_LCR);
  });

  it("une liste dont l'émetteur n'est pas installé n'est pas installée", async () => {
    annuaire.comportement = { entrees: new Map([[DN_LCR, { certificateRevocationList: [DER_LCR] }]]) };
    const { base, journal } = baseDoublee({ autorites: ["racine"] });
    const r = await telechargerListeRevocation(base, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode });
    assert.equal(r.conforme, false);
    assert.equal(journal.listes.length, 0);
    assert.ok(r.valeurs[0].constats.some((c) => c.startsWith("emetteur")));
  });

  it("une liste altérée d'un seul octet n'est pas installée", async () => {
    const alteree = DER_LCR.slice();
    alteree[alteree.length - 5] ^= 0x01; // dans la signature
    annuaire.comportement = { entrees: new Map([[DN_LCR, { certificateRevocationList: [alteree] }]]) };
    const { base, journal } = baseDoublee();
    const r = await telechargerListeRevocation(base, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode });
    assert.equal(r.conforme, false);
    assert.equal(journal.listes.length, 0);
    assert.ok(r.valeurs[0].constats.some((c) => c.startsWith("signature")));
  });
});

describe("§ 5.3 — les autorités, déposées depuis les fichiers du GIE", () => {
  it("installe l'AC racine et l'AC intermédiaire, et dit laquelle est auto-signée", async () => {
    const { base, journal } = baseDoublee();
    const racine = await installerAutorite(base, derCert("racine"));
    const inter = await installerAutorite(base, derCert("intermediaire"));
    assert.equal(racine.autoSigne, true);
    assert.equal(inter.autoSigne, false);
    assert.equal(journal.certificats.length, 2);
    assert.ok(journal.certificats.every((c) => c.role === "autorite" && c.bal === "" && c.environnement === "VALIDATION"));
    assert.equal(racine.empreinte, await empreinteSha256(derCert("racine")));
  });
});

describe("Les colonnes binaires rendues par PostgREST", () => {
  it("se décodent depuis \\x et l'hexadécimal", () => {
    assert.deepEqual([...depuisBytea("\\x3082ac01")], [0x30, 0x82, 0xac, 0x01]);
    assert.throws(() => depuisBytea("\\x3g"), /illisible/);
  });
});

// -----------------------------------------------------------------------------
// Le profil GIE_VALIDATION : l'IGC OSI de test signe en SHA-1.
// -----------------------------------------------------------------------------

describe("Une liste de révocation signée en SHA-1, comme celle de l'IGC OSI de test", () => {
  let pkiSha1 = "";
  const derSha1 = (fichier: string, etiquette: string) =>
    depuisPem(readFileSync(join(pkiSha1, fichier), "utf8"), etiquette);

  before(() => {
    pkiSha1 = mkdtempSync(join(tmpdir(), "tsf-pki-sha1-lcr-"));
    execFileSync(
      join(dirname(fileURLToPath(import.meta.url)), "../../../scripts/make_test_pki.sh"),
      [pkiSha1],
      { env: { ...process.env, TSF_TEST_DIGEST: "sha1" }, stdio: "ignore" },
    );
  });
  after(() => rmSync(pkiSha1, { recursive: true, force: true }));

  const monter = () => {
    annuaire.comportement = {
      entrees: new Map([[DN_LCR, { "certificateRevocationList;binary": [derSha1("lcr.pem", "X509 CRL")] }]]),
    };
    return baseDoublee({
      derAutorites: [derSha1("racine.crt", "CERTIFICATE"), derSha1("intermediaire.crt", "CERTIFICATE")],
    });
  };

  it("est installée sous GIE_VALIDATION", async () => {
    const { base, journal } = monter();
    const r = await telechargerListeRevocation(base, {
      sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode, environnementTransport: "GIE_VALIDATION",
    });
    assert.equal(r.conforme, true, JSON.stringify(r.valeurs[0]?.constats));
    assert.equal(journal.listes.length, 1);
  });

  it("n'est pas installée hors du profil, et le rapport dit pourquoi", async () => {
    const { base, journal } = monter();
    await assert.rejects(
      telechargerListeRevocation(base, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode, environnementTransport: "CNDA_TEST" }),
      (e: unknown) => e instanceof PrerequisManquants && e.manquants.some((c) => c.controle === "environnement_gie_validation"),
      "hors GIE_VALIDATION, le test d'annuaire n'est même pas lancé",
    );
    // Sans profil déclaré (appel direct), la signature SHA-1 est refusée.
    const r = await telechargerListeRevocation(base, { sujetAttendu: SUJET_LABO, ouvrir: ouvrirNode });
    assert.equal(r.conforme, false);
    assert.equal(journal.listes.length, 0);
    assert.ok(r.valeurs[0].constats.some((c) => /sha1WithRSAEncryption.*GIE_VALIDATION/.test(c)));
  });

  it("l'aperçu signale le profil manquant, sans rien ouvrir", async () => {
    const { base } = baseDoublee();
    const avant = annuaire.connexions;
    const hors = await apercuAnnuaire(base, "ANNUAIRE_LCR", null, "");
    const dans = await apercuAnnuaire(base, "ANNUAIRE_LCR", null, "GIE_VALIDATION");
    assert.equal(annuaire.connexions, avant);
    assert.equal(hors.controles.find((c) => c.controle === "environnement_gie_validation")?.ok, false);
    assert.equal(dans.controles.find((c) => c.controle === "environnement_gie_validation")?.ok, true);
    assert.equal(hors.executable, false);
  });
});
