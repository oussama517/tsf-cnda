// =============================================================================
// L'annuaire de l'IGC OSI — tests 5.5 et 5.6 de VALID-PTV-001 v1.06.
//
// CE QUE LE PLAN DEMANDE
//
//   § 5.5 « Acquisition d'un certificat » : télécharger le certificat d'une BAL
//   (attribut `userCertificate`), et le stocker s'il est signé par l'OSI,
//   valide à la date du jour, non révoqué, et si son sujet est conforme.
//
//   § 5.6 « Téléchargement de la liste de révocation » : télécharger la liste
//   publiée par l'AC de test (attribut `certificateRevocationList`) et
//   l'installer.
//
// CE QUI EST DÉJÀ ÉPROUVÉ, ET QU'ON RÉEMPLOIE
//
// La lecture du DER (`x509.ts`), les six contrôles d'ETS-DT-001 § 6.2.4
// (`verifierCertificat`), l'import en base (`import_gie_certificate`,
// `import_gie_revocation_list`) : la source unique du certificat de chiffrement
// reste celle qu'elle était. Ce module ajoute le téléchargement, et la trace.
//
// L'ORDRE 5.5 PUIS 5.6
//
// Le critère « non révoqué » du § 5.5 ne s'établit qu'avec une liste. Quand le
// test 5.5 passe avant le 5.6 et qu'aucune liste n'est installée, ce seul
// critère est REPORTÉ, et dit tel : le test 5.6 contrôle ensuite les
// certificats installés contre la liste qu'il vient de poser. Rien ne chiffre
// entre-temps — le sélecteur exige une liste, et le chiffreur refait les six
// contrôles au moment d'envoyer.
//
// RIEN SANS PRÉREQUIS
//
// Avant d'ouvrir une connexion, les contrôles de `gie_campaign_checks()` doivent
// être tous verts : profil de campagne, mode test, point d'accès cité, et les
// certificats d'autorité du § 5.3. Un test qui échouerait à coup sûr n'a pas à
// laisser une ligne de trace.
// =============================================================================

import { concat, depuisBase64, enfants, hex, lire, lireOid } from "./der.ts";
import { adresseAnnuaire, ErreurLdap, type OuvrirConnexion, rechercherAttribut } from "./ldap.ts";
import {
  type Certificat,
  hachageDeSignature,
  type ListeRevocation,
  lireCertificat,
  lireListeRevocation,
  motifAlgorithmeRefuse,
  nomEnTexte,
  verifierCertificat,
} from "./x509.ts";

export type TestAnnuaire = "ANNUAIRE_CERTIFICAT" | "ANNUAIRE_LCR";

/** La campagne se déroule sur le frontal de Validation, et seulement là. */
const ENVIRONNEMENT = "VALIDATION" as const;

export interface PointAnnuaire {
  readonly id: string;
  readonly host: string;
  readonly dn_template: string;
  readonly attribute: string;
  readonly source: string;
}

export interface Controle {
  readonly controle: string;
  readonly categorie: string;
  readonly ok: boolean;
  readonly detail: string;
}

/** Ce que ce module demande à la base. `BaseTsf` l'implémente ; les tests, un double. */
export interface BaseAnnuaire {
  controlesCampagne(test: string): Promise<Controle[]>;
  pointAnnuaire(environnement: string, usage: "certificat" | "revocation"): Promise<PointAnnuaire>;
  estBalFrontalVl(bal: string): Promise<boolean>;
  autoritesInstallees(environnement: string): Promise<Uint8Array[]>;
  listeRevocationInstallee(environnement: string): Promise<Uint8Array | null>;
  certificatsDestinataires(environnement: string): Promise<Array<{ bal: string; serial: string; fingerprint: string }>>;
  importerCertificatGie(p: {
    role: "destinataire" | "autorite";
    environnement: string;
    bal: string;
    sujet: string;
    serie: string;
    empreinte: string;
    debut: Date;
    fin: Date;
    derBase64: string;
  }): Promise<unknown>;
  importerListeRevocation(p: {
    environnement: string;
    emetteur: string;
    emiseLe: Date;
    prochaineLe: Date | null;
    series: string[];
    derBase64: string;
  }): Promise<unknown>;
  consignerExecutionAnnuaire(p: {
    test: TestAnnuaire;
    dn: string;
    attribut: string;
    empreinte: string;
    conforme: boolean;
    verification: string;
  }): Promise<string>;
}

export interface OptionsAnnuaire {
  /** Les composantes attendues du champ Objet — les mêmes que pour chiffrer. */
  readonly sujetAttendu: Record<string, string>;
  readonly ouvrir?: OuvrirConnexion;
  readonly maintenant?: Date;
  readonly delaiMs?: number;
  /**
   * `TELETRANSMISSION_ENV`. Les signatures SHA-1 de l'IGC OSI de test ne sont
   * admises que sous GIE_VALIDATION ; ailleurs, elles sont refusées comme avant.
   */
  readonly environnementTransport?: string;
}

/** Un prérequis manque : rien n'a été téléchargé, rien n'a été consigné. */
export class PrerequisManquants extends Error {
  readonly manquants: Controle[];

  constructor(test: string, manquants: Controle[]) {
    super(
      `Le test ${test} n'est pas exécutable : ${manquants.length} prérequis manquant(s). ` +
        "Aucune connexion n'a été ouverte.",
    );
    this.name = "PrerequisManquants";
    this.manquants = manquants;
  }
}

export interface ValeurExaminee {
  readonly empreinte: string;
  readonly serie: string;
  readonly sujet: string;
  readonly emetteur: string;
  readonly debut: string;
  readonly fin: string;
  readonly conforme: boolean;
  readonly importe: boolean;
  readonly constats: string[];
}

export interface RapportAnnuaire {
  readonly test: TestAnnuaire;
  readonly paragraphe: string;
  readonly hote: string;
  readonly port: number;
  readonly dn: string;
  readonly attribut: string;
  readonly conforme: boolean;
  /** SHA-256 du DER retenu, au format d'OpenSSL : de quoi comparer avec `ldapsearch`. */
  readonly empreinte: string;
  readonly valeurs: ValeurExaminee[];
  /** Le texte consigné dans la trace de campagne. */
  readonly verification: string;
  readonly executionId: string;
}

// --- Aperçu : ce qui partirait, sans rien ouvrir -----------------------------

export interface ApercuAnnuaire {
  readonly test: TestAnnuaire;
  readonly paragraphe: string;
  readonly hote: string;
  readonly port: number;
  readonly dn: string;
  readonly attribut: string;
  readonly source: string;
  readonly controles: Controle[];
  readonly executable: boolean;
  /** La même requête par l'outil de référence, pour la preuve croisée. */
  readonly commandeLdapsearch: string;
}

export async function apercuAnnuaire(
  base: BaseAnnuaire,
  test: TestAnnuaire,
  bal: string | null,
  environnementTransport?: string,
): Promise<ApercuAnnuaire> {
  const usage = test === "ANNUAIRE_LCR" ? "revocation" : "certificat";
  const point = await base.pointAnnuaire(ENVIRONNEMENT, usage);
  const controles = [...await base.controlesCampagne(test)];

  // L'IGC OSI de test signe en SHA-1 : ses certificats et sa liste ne se
  // vérifient que sous le profil GIE_VALIDATION. Hors de lui, le test
  // échouerait à coup sûr — il n'a pas à laisser une trace.
  if (environnementTransport !== undefined) {
    controles.push({
      controle: "environnement_gie_validation",
      categorie: "externe",
      ok: environnementTransport === "GIE_VALIDATION",
      detail: environnementTransport === "GIE_VALIDATION"
        ? "TELETRANSMISSION_ENV=GIE_VALIDATION : signatures SHA-1 de l'IGC OSI de test admises."
        : `TELETRANSMISSION_ENV vaut « ${environnementTransport || "(non défini)"} » : les tests d'annuaire de la campagne exigent GIE_VALIDATION.`,
    });
  }

  if (test === "ANNUAIRE_CERTIFICAT") {
    const connue = bal !== null && await base.estBalFrontalVl(bal);
    controles.push({
      controle: "bal_du_plan",
      categorie: "local",
      ok: connue,
      detail: connue
        ? `BAL ${bal}, citée au § 3.1.`
        : `« ${bal ?? ""} » n'est pas une BAL AMO du frontal de Validation (§ 3.1) : 01996@996.01.rss.fr ou 02997@997.02.rss.fr.`,
    });
  }

  const dn = test === "ANNUAIRE_CERTIFICAT" ? point.dn_template.replace("{bal}", bal ?? "{bal}") : point.dn_template;
  const { hote, port } = adresseAnnuaire(point.host);
  return {
    test,
    paragraphe: test === "ANNUAIRE_LCR" ? "§ 5.6" : "§ 5.5",
    hote,
    port,
    dn,
    attribut: point.attribute,
    source: point.source,
    controles,
    executable: controles.every((c) => c.ok),
    commandeLdapsearch:
      `ldapsearch -x -LLL -H ldap://${hote}:${port} -b '${dn}' -s base '(objectClass=*)' ${point.attribute}`,
  };
}

// --- § 5.5 : acquisition d'un certificat -------------------------------------

export async function acquerirCertificat(
  base: BaseAnnuaire,
  bal: string,
  options: OptionsAnnuaire,
): Promise<RapportAnnuaire> {
  const apercu = await apercuAnnuaire(base, "ANNUAIRE_CERTIFICAT", bal, options.environnementTransport);
  const admettreSha1 = options.environnementTransport === "GIE_VALIDATION";
  exigerPrerequis(apercu);

  const maintenant = options.maintenant ?? new Date();
  const trouve = await telecharger(base, apercu, options);
  if ("echec" in trouve) return trouve.echec;

  const autorites = lireTous(await base.autoritesInstallees(ENVIRONNEMENT));
  const derLcr = await base.listeRevocationInstallee(ENVIRONNEMENT);
  const lcr = derLcr ? lireListeRevocation(derLcr) : null;

  const valeurs: ValeurExaminee[] = [];
  for (const der of trouve.valeurs) {
    const empreinte = await empreinteSha256(der);
    let certificat: Certificat;
    try {
      certificat = lireCertificat(der);
    } catch (erreur) {
      valeurs.push(illisible(empreinte, erreur));
      continue;
    }

    const verdict = await verifierCertificat(certificat, {
      sujetAttendu: options.sujetAttendu,
      adresseDestinataire: bal,
      autorites,
      listeRevocation: lcr,
      maintenant,
      admettreSha1,
    });
    // Sans liste installée, le seul échec « non_revoque » possible est
    // l'absence de liste : c'est lui, et lui seul, qui est reporté au § 5.6.
    const echecs = lcr ? verdict.echecs : verdict.echecs.filter((e) => e.code !== "non_revoque");
    const constats = echecs.map((e) => `${e.code} : ${e.message}`);
    if (!lcr) constats.push("non révoqué : à établir par le test 5.6, aucune liste de révocation n'étant encore installée");
    const conforme = echecs.length === 0;

    if (conforme) {
      await base.importerCertificatGie({
        role: "destinataire",
        environnement: ENVIRONNEMENT,
        bal,
        sujet: nomEnTexte(certificat.sujetDer),
        serie: certificat.serie,
        empreinte,
        debut: certificat.debutValidite,
        fin: certificat.finValidite,
        derBase64: enBase64(der),
      });
    }

    valeurs.push({
      empreinte,
      serie: certificat.serie,
      sujet: nomEnTexte(certificat.sujetDer),
      emetteur: nomEnTexte(certificat.emetteurDer),
      debut: certificat.debutValidite.toISOString(),
      fin: certificat.finValidite.toISOString(),
      conforme,
      importe: conforme,
      constats: conforme && lcr ? ["six contrôles d'ETS-DT-001 § 6.2.4 satisfaits"] : constats,
    });
  }

  return await consigner(base, apercu, trouve.attribut, valeurs);
}

// --- § 5.6 : la liste de révocation ------------------------------------------

export async function telechargerListeRevocation(
  base: BaseAnnuaire,
  options: OptionsAnnuaire,
): Promise<RapportAnnuaire> {
  const apercu = await apercuAnnuaire(base, "ANNUAIRE_LCR", null, options.environnementTransport);
  const admettreSha1 = options.environnementTransport === "GIE_VALIDATION";
  exigerPrerequis(apercu);

  const maintenant = options.maintenant ?? new Date();
  const trouve = await telecharger(base, apercu, options);
  if ("echec" in trouve) return trouve.echec;

  const autorites = lireTous(await base.autoritesInstallees(ENVIRONNEMENT));
  const installes = await base.certificatsDestinataires(ENVIRONNEMENT);

  const valeurs: ValeurExaminee[] = [];
  for (const der of trouve.valeurs) {
    const empreinte = await empreinteSha256(der);
    let lcr: ListeRevocation;
    try {
      lcr = lireListeRevocation(der);
    } catch (erreur) {
      valeurs.push(illisible(empreinte, erreur));
      continue;
    }

    const constats: string[] = [];
    const autorite = autorites.find((a) => memesOctets(a.sujetDer, lcr.emetteurDer));
    if (!autorite) {
      constats.push(
        `emetteur : aucune autorité installée ne porte le nom « ${nomEnTexte(lcr.emetteurDer)} » (VALID-PTV-001 § 5.3).`,
      );
    } else {
      const refus = await refusSignatureListe(der, autorite, admettreSha1);
      if (refus) constats.push(`signature : ${refus}`);
    }
    if (lcr.emiseLe > maintenant) {
      constats.push(`date : la liste se dit émise le ${lcr.emiseLe.toISOString()}, dans le futur.`);
    }
    if (lcr.prochaineLe && lcr.prochaineLe < maintenant) {
      constats.push(`date : la liste a expiré le ${lcr.prochaineLe.toISOString().slice(0, 10)}.`);
    }
    const conforme = constats.length === 0;

    if (conforme) {
      await base.importerListeRevocation({
        environnement: ENVIRONNEMENT,
        emetteur: nomEnTexte(lcr.emetteurDer),
        emiseLe: lcr.emiseLe,
        prochaineLe: lcr.prochaineLe,
        series: [...lcr.revoques],
        derBase64: enBase64(der),
      });
      constats.push(
        `installée : émise le ${lcr.emiseLe.toISOString().slice(0, 10)}, ${lcr.revoques.size} numéro(s) révoqué(s), ` +
          `prochaine le ${lcr.prochaineLe ? lcr.prochaineLe.toISOString().slice(0, 10) : "non précisée"}`,
      );
      // Le critère « non révoqué » du § 5.5, établi maintenant qu'une liste existe.
      for (const c of installes) {
        constats.push(
          lcr.revoques.has(c.serial)
            ? `certificat de ${c.bal} (série ${c.serial}) : RÉVOQUÉ — il ne chiffrera plus`
            : `certificat de ${c.bal} (série ${c.serial}) : non révoqué — critère du § 5.5 établi`,
        );
      }
    }

    valeurs.push({
      empreinte,
      serie: "",
      sujet: "",
      emetteur: nomEnTexte(lcr.emetteurDer),
      debut: lcr.emiseLe.toISOString(),
      fin: lcr.prochaineLe ? lcr.prochaineLe.toISOString() : "",
      conforme,
      importe: conforme,
      constats,
    });
  }

  return await consigner(base, apercu, trouve.attribut, valeurs);
}

// --- Les autorités du § 5.3 --------------------------------------------------

/**
 * Installe un certificat d'autorité FOURNI PAR LE GIE (AC Racine, AC
 * FACTURATION-TEST).
 *
 * Rien n'est téléchargé ni deviné : l'opérateur dépose le fichier reçu. Le
 * rapport rend sujet, émetteur et empreinte, à comparer avec ceux que le GIE
 * publie avant de s'y fier.
 */
export async function installerAutorite(
  base: BaseAnnuaire,
  der: Uint8Array,
): Promise<{ sujet: string; emetteur: string; serie: string; empreinte: string; autoSigne: boolean; fin: string }> {
  const certificat = lireCertificat(der);
  const empreinte = await empreinteSha256(der);
  await base.importerCertificatGie({
    role: "autorite",
    environnement: ENVIRONNEMENT,
    bal: "",
    sujet: nomEnTexte(certificat.sujetDer),
    serie: certificat.serie,
    empreinte,
    debut: certificat.debutValidite,
    fin: certificat.finValidite,
    derBase64: enBase64(der),
  });
  return {
    sujet: nomEnTexte(certificat.sujetDer),
    emetteur: nomEnTexte(certificat.emetteurDer),
    serie: certificat.serie,
    empreinte,
    autoSigne: memesOctets(certificat.sujetDer, certificat.emetteurDer),
    fin: certificat.finValidite.toISOString(),
  };
}

// --- Les certificats révoqués des tests 6.9.1.2 et 6.9.1.4 ------------------

/**
 * Dépose un certificat révoqué FOURNI PAR LE GIE avec le plan de tests
 * (« les Certificats à utiliser sont ceux fournis avec le plan de tests par
 * le GIE SESAM-Vitale »). Il ne va pas dans le magasin ordinaire : la base le
 * range à part, pour ce test seulement.
 */
export async function deposerCertificatRevoque(
  base: {
    importerCertificatRevoque(p: {
      test: string;
      derBase64: string;
      empreinte: string;
      serie: string;
      sujet: string;
      debut: Date;
      fin: Date;
      source: string;
    }): Promise<unknown>;
  },
  test: string,
  der: Uint8Array,
  source: string,
): Promise<{ test: string; sujet: string; serie: string; empreinte: string; fin: string }> {
  const certificat = lireCertificat(der);
  const empreinte = await empreinteSha256(der);
  await base.importerCertificatRevoque({
    test,
    derBase64: enBase64(der),
    empreinte,
    serie: certificat.serie,
    sujet: nomEnTexte(certificat.sujetDer),
    debut: certificat.debutValidite,
    fin: certificat.finValidite,
    source,
  });
  return {
    test,
    sujet: nomEnTexte(certificat.sujetDer),
    serie: certificat.serie,
    empreinte,
    fin: certificat.finValidite.toISOString(),
  };
}

// --- Outils ------------------------------------------------------------------

/**
 * La requête LDAP. Un refus de l'annuaire — entrée absente, délai, bind
 * refusé — est un RÉSULTAT du test : il est consigné comme tel, puis rendu.
 */
async function telecharger(
  base: BaseAnnuaire,
  apercu: ApercuAnnuaire,
  options: OptionsAnnuaire,
): Promise<{ attribut: string; valeurs: Uint8Array[] } | { echec: RapportAnnuaire }> {
  try {
    return await rechercherAttribut(
      { hote: apercu.hote, port: apercu.port, dn: apercu.dn, attribut: apercu.attribut, delaiMs: options.delaiMs },
      options.ouvrir,
    );
  } catch (erreur) {
    if (!(erreur instanceof ErreurLdap)) throw erreur;
    const verification = `annuaire : ${erreur.code} — ${erreur.message}`;
    const executionId = await base.consignerExecutionAnnuaire({
      test: apercu.test,
      dn: apercu.dn,
      attribut: apercu.attribut,
      empreinte: "",
      conforme: false,
      verification,
    });
    return {
      echec: {
        test: apercu.test,
        paragraphe: apercu.paragraphe,
        hote: apercu.hote,
        port: apercu.port,
        dn: apercu.dn,
        attribut: apercu.attribut,
        conforme: false,
        empreinte: "",
        valeurs: [],
        verification,
        executionId,
      },
    };
  }
}

function exigerPrerequis(apercu: ApercuAnnuaire): void {
  const manquants = apercu.controles.filter((c) => !c.ok);
  if (manquants.length > 0) throw new PrerequisManquants(`${apercu.test} (${apercu.paragraphe})`, manquants);
}

async function consigner(
  base: BaseAnnuaire,
  apercu: ApercuAnnuaire,
  attributRendu: string,
  valeurs: ValeurExaminee[],
): Promise<RapportAnnuaire> {
  const retenue = valeurs.find((v) => v.conforme) ?? valeurs[0];
  const conforme = valeurs.some((v) => v.conforme);
  const verification = valeurs
    .map((v, i) => `valeur ${i + 1} (${v.empreinte.slice(0, 23)}…) : ${v.conforme ? "conforme" : "refusée"} — ${v.constats.join(" ; ")}`)
    .join(" | ");
  const executionId = await base.consignerExecutionAnnuaire({
    test: apercu.test,
    dn: apercu.dn,
    attribut: attributRendu,
    empreinte: retenue?.empreinte ?? "",
    conforme,
    verification,
  });
  return {
    test: apercu.test,
    paragraphe: apercu.paragraphe,
    hote: apercu.hote,
    port: apercu.port,
    dn: apercu.dn,
    attribut: attributRendu,
    conforme,
    empreinte: retenue?.empreinte ?? "",
    valeurs,
    verification,
    executionId,
  };
}

function illisible(empreinte: string, erreur: unknown): ValeurExaminee {
  return {
    empreinte,
    serie: "",
    sujet: "",
    emetteur: "",
    debut: "",
    fin: "",
    conforme: false,
    importe: false,
    constats: [`illisible : ${erreur instanceof Error ? erreur.message : String(erreur)}`],
  };
}

function lireTous(ders: Uint8Array[]): Certificat[] {
  const sortie: Certificat[] = [];
  for (const der of ders) {
    try {
      sortie.push(lireCertificat(der));
    } catch {
      // Une autorité illisible n'autorise rien : elle est simplement absente.
    }
  }
  return sortie;
}

function memesOctets(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && a.every((o, i) => o === b[i]);
}

/** SHA-256 au format d'OpenSSL (`-fingerprint -sha256`) : hexadécimal majuscule, deux-points. */
export async function empreinteSha256(der: Uint8Array): Promise<string> {
  const condensat = new Uint8Array(await crypto.subtle.digest("SHA-256", der));
  return hex(condensat).toUpperCase().match(/../g)!.join(":");
}

function enBase64(octets: Uint8Array): string {
  let binaire = "";
  for (const o of octets) binaire += String.fromCharCode(o);
  return btoa(binaire);
}

/** PEM ou base 64 nue → DER. L'opérateur dépose ce que le GIE lui a remis, sous l'une ou l'autre forme. */
export function derDepuisTexte(texte: string): Uint8Array {
  const pem = texte.match(/-----BEGIN [^-]+-----([\s\S]*?)-----END [^-]+-----/);
  return depuisBase64(pem ? pem[1] : texte);
}

/**
 * La liste est-elle signée par cette autorité ? Rend le motif du refus, ou null.
 *
 * Elle arrive par un annuaire en clair : sans cette vérification, n'importe
 * quel intermédiaire pourrait retirer un numéro révoqué, et l'on chiffrerait
 * vers un certificat que l'OSI a pourtant retiré. Le hachage suit la même règle
 * que pour les certificats : SHA-1 sous GIE_VALIDATION seulement.
 */
async function refusSignatureListe(der: Uint8Array, autorite: Certificat, admettreSha1: boolean): Promise<string | null> {
  try {
    const [tbs, algorithme, signature] = enfants(lire(der));
    const oid = lireOid(enfants(algorithme)[0]);
    const hachage = hachageDeSignature(oid, admettreSha1);
    if (!hachage) return motifAlgorithmeRefuse(oid);
    const cle = await crypto.subtle.importKey(
      "spki",
      autorite.clePubliqueDer,
      { name: "RSASSA-PKCS1-v1_5", hash: hachage },
      false,
      ["verify"],
    );
    // BIT STRING : le premier octet compte les bits inutilisés.
    const valide = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", cle, signature.valeur.subarray(1), concat(tbs.brut));
    return valide ? null : "la liste n'est pas signée par l'autorité qu'elle désigne.";
  } catch {
    return "la signature de la liste est illisible.";
  }
}

export { ErreurLdap };
