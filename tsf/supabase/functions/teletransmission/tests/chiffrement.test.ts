// =============================================================================
// Le chiffrement, éprouvé hors ligne.
//
// CE QUE CES TESTS ÉTABLISSENT, ET CE QU'ILS N'ÉTABLISSENT PAS
//
// Ils établissent que notre objet CMS est bien formé : la preuve n'est pas une
// assertion sur nos propres octets, mais le fait qu'OPENSSL le déchiffre. Une
// implémentation qui se relit elle-même ne prouve rien ; celle qui est relue
// par une implémentation de référence, si.
//
// Ils n'établissent pas que le Frontal l'acceptera. Cette preuve-là ne
// s'obtient qu'en campagne, et aucun test local ne peut en tenir lieu.
//
// Les certificats employés sont ceux d'une autorité créée par
// `make_test_pki.sh`. Ils ne viennent pas du GIE, ne l'imitent pas, et les
// valeurs attendues du sujet sont fournies test par test — c'est précisément ce
// qui permettra de raccorder les vrais sans toucher à une ligne.
// =============================================================================

import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { after, before, describe, it } from "node:test";

import { depuisPem, enfants, hex, integer, lire, lireOid, oid, sequence } from "../der.ts";
import { lireCertificat, lireListeRevocation, verifierCertificat } from "../x509.ts";
import type { AttendusCertificat, Certificat, ListeRevocation } from "../x509.ts";
import {
  ChiffrementRefuse,
  ChiffreurCms,
  compresserGzip,
  decompresserGzip,
  TAILLE_MAXIMALE,
} from "../chiffrement.ts";

const PKI = process.env.TSF_TEST_PKI;
if (!PKI) {
  throw new Error(
    "TSF_TEST_PKI n'est pas défini : lancez ces tests par supabase/scripts/run_transport_tests.sh, " +
      "qui fabrique l'infrastructure de clés de laboratoire.",
  );
}

const BAL = process.env.TSF_TEST_BAL ?? "01996@996.01.rss.fr";

function certificat(nom: string): Certificat {
  return lireCertificat(depuisPem(readFileSync(join(PKI!, `${nom}.crt`), "utf8"), "CERTIFICATE"));
}

let racine: Certificat;
let intermediaire: Certificat;
let destinataire: Certificat;
let revoque: Certificat;
let perime: Certificat;
let sansUsage: Certificat;
let lcr: ListeRevocation;

before(() => {
  racine = certificat("racine");
  intermediaire = certificat("intermediaire");
  destinataire = certificat("destinataire");
  revoque = certificat("revoque");
  perime = certificat("perime");
  sansUsage = certificat("sans_usage");
  lcr = lireListeRevocation(
    depuisPem(readFileSync(join(PKI!, "lcr.pem"), "utf8"), "X509 CRL"),
  );
});

/** Ce qu'on attend du certificat : fourni, jamais codé en dur dans le module. */
function attendus(surcharge: Partial<AttendusCertificat> = {}): AttendusCertificat {
  return {
    sujetAttendu: { C: "FR", O: "TSF-LABO", OU: "AC-FACTURATION-LOCALE" },
    adresseDestinataire: BAL,
    autorites: [racine, intermediaire],
    listeRevocation: lcr,
    ...surcharge,
  };
}

// ---------------------------------------------------------------------------

describe("DER", () => {
  it("encode et relit une séquence", () => {
    const brut = sequence(integer(42), oid("1.2.840.113549.1.7.1"));
    const [a, b] = enfants(lire(brut));
    assert.equal(a.valeur[0], 42);
    assert.equal(lireOid(b), "1.2.840.113549.1.7.1");
  });

  it("préfixe d'un zéro un entier dont le bit de poids fort est à un", () => {
    // Sans ce zéro, 200 se lirait comme un nombre négatif.
    const e = lire(integer(200));
    assert.equal(e.valeur.length, 2);
    assert.equal(e.valeur[0], 0x00);
    assert.equal(e.valeur[1], 0xc8);
  });

  it("refuse une longueur en forme indéfinie", () => {
    // Interdite en DER. La refuser vaut mieux que de chercher un terminateur.
    assert.throws(() => lire(Uint8Array.from([0x30, 0x80, 0x00, 0x00])), /indéfinie/);
  });

  it("refuse un élément tronqué plutôt que de lire au-delà", () => {
    assert.throws(() => lire(Uint8Array.from([0x30, 0x10, 0x01])), /tronqué/);
  });
});

describe("Certificat", () => {
  it("lit le sujet, la série, le SubjectAltName et le Key Usage", () => {
    assert.equal(destinataire.sujet.CN, BAL);
    assert.equal(destinataire.sujet.C, "FR");
    assert.match(destinataire.serie, /^[0-9A-F]+$/);
    assert.deepEqual(destinataire.adresses, [BAL]);
    assert.equal(destinataire.keyUsage.present, true);
    assert.equal(destinataire.keyUsage.critique, true);
    assert.equal(destinataire.keyUsage.digitalSignature, true);
    assert.equal(destinataire.keyUsage.keyEncipherment, true);
    assert.equal(destinataire.keyUsage.nonRepudiation, true);
  });

  it("lit une fenêtre de validité cohérente", () => {
    assert.ok(destinataire.debutValidite < destinataire.finValidite);
    assert.ok(destinataire.finValidite > new Date());
  });

  it("désigne son émetteur par la forme DER, pas par le texte", () => {
    // Le sujet de l'intermédiaire EST l'émetteur du destinataire.
    assert.equal(hex(intermediaire.sujetDer), hex(destinataire.emetteurDer));
  });
});

describe("Liste de révocation", () => {
  it("porte le numéro de série révoqué, et lui seul", () => {
    assert.ok(lcr.revoques.has(revoque.serie), "le certificat révoqué doit y figurer");
    assert.ok(!lcr.revoques.has(destinataire.serie), "le certificat valide ne doit pas y figurer");
  });

  it("annonce sa prochaine mise à jour", () => {
    assert.ok(lcr.prochaineLe instanceof Date);
    assert.ok(lcr.prochaineLe! > new Date());
  });
});

describe("Les six vérifications d'ETS-DT-001 § 6.2.4", () => {
  it("accepte un certificat conforme", async () => {
    const v = await verifierCertificat(destinataire, attendus());
    assert.equal(v.conforme, true, JSON.stringify(v.echecs));
  });

  it("refuse un certificat révoqué", async () => {
    const v = await verifierCertificat(revoque, attendus());
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "non_revoque"));
  });

  it("refuse un certificat périmé", async () => {
    const v = await verifierCertificat(perime, attendus());
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "validite_dates"));
  });

  it("refuse un certificat sans Key Usage", async () => {
    const v = await verifierCertificat(sansUsage, attendus());
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "key_usage"));
  });

  it("refuse un champ Objet qui ne correspond pas", async () => {
    const v = await verifierCertificat(
      destinataire,
      attendus({ sujetAttendu: { C: "FR", O: "GIE-SESAM-VITALE", OU: "AC-FACTURATION" } }),
    );
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "objet_du_certificat"));
  });

  it("refuse un SubjectAltName qui ne porte pas l'adresse du destinataire", async () => {
    const v = await verifierCertificat(
      destinataire,
      attendus({ adresseDestinataire: "02997@997.02.rss.fr" }),
    );
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "subject_alt_name"));
  });

  it("refuse quand aucune autorité connue n'a signé le certificat", async () => {
    const v = await verifierCertificat(destinataire, attendus({ autorites: [racine] }));
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "chaine_de_confiance"));
  });

  it("refuse quand la liste de révocation manque, et dit pourquoi", async () => {
    // Le comportement n'est documenté nulle part : refuser est le choix
    // prudent, et le message doit le dire pour qu'on puisse le rediscuter.
    const v = await verifierCertificat(destinataire, attendus({ listeRevocation: null }));
    assert.equal(v.conforme, false);
    const echec = v.echecs.find((e) => e.code === "non_revoque");
    assert.ok(echec);
    assert.match(echec!.message, /prudent/);
  });

  it("rend TOUS les échecs, pas seulement le premier", async () => {
    // Un certificat périmé ET dont on n'attend pas ce sujet : deux motifs.
    const v = await verifierCertificat(
      perime,
      attendus({ sujetAttendu: { O: "AUTRE CHOSE" } }),
    );
    assert.ok(v.echecs.length >= 2, "diagnostiquer suppose de voir tous les motifs");
  });

  it("vérifie une vraie signature, et non la seule concordance des noms", async () => {
    // On altère un octet de la partie signée : la parenté doit tomber.
    const falsifie: Certificat = {
      ...destinataire,
      tbsDer: (() => {
        const copie = Uint8Array.from(destinataire.tbsDer);
        copie[copie.length - 1] ^= 0xff;
        return copie;
      })(),
    };
    const v = await verifierCertificat(falsifie, attendus());
    assert.equal(v.conforme, false);
    assert.ok(v.echecs.some((e) => e.code === "chaine_de_confiance"));
  });
});

/** Déchiffre par OpenSSL — l'implémentation de référence, pas la nôtre. */
function dechiffrer(der: Uint8Array, nom: string): Buffer {
  const chemin = join(PKI!, nom);
  writeFileSync(chemin, der);
  return execFileSync("openssl", [
    "cms", "-decrypt", "-inform", "DER", "-in", chemin,
    "-inkey", join(PKI!, "destinataire.key"),
    "-recip", join(PKI!, "destinataire.crt"),
  ]);
}

/** Découpe l'entité MIME : en-têtes, puis corps décodé du base 64. */
function entite(clair: Buffer): { entetes: string[]; corps: Uint8Array } {
  const texte = clair.toString("latin1");
  const separateur = texte.indexOf("\r\n\r\n");
  assert.ok(separateur > 0, "l'entité doit séparer en-têtes et corps par une ligne vide");
  const entetes = texte.slice(0, separateur).split("\r\n");
  const base64 = texte.slice(separateur + 4).replace(/\s+/g, "");
  return { entetes, corps: new Uint8Array(Buffer.from(base64, "base64")) };
}

describe("Objet CMS", () => {
  const chiffreur = new ChiffreurCms();
  const contenu = new TextEncoder().encode(
    "000TP992521013      CP00000001000348   " + "\n" + "1992521013000348001\n",
  );

  it("produit un objet qu'OpenSSL déchiffre", async () => {
    // LE TEST QUI COMPTE. Notre DER est relu par une implémentation de
    // référence : c'est la seule façon de savoir qu'il est correct.
    const flux = await chiffreur.chiffrer({
      nomFichier: "992521013_LOT-2026-001.b2",
      contenu,
      compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire,
      attendus: attendus(),
    });

    const chemin = join(PKI!, "cas_clair.p7m");
    writeFileSync(chemin, flux.cmsDer);
    const clair = execFileSync("openssl", [
      "cms", "-decrypt", "-inform", "DER", "-in", chemin,
      "-inkey", join(PKI!, "destinataire.key"),
      "-recip", join(PKI!, "destinataire.crt"),
    ]);

    // Ce qu'OpenSSL rend est l'entité MIME intérieure. Sa forme est celle
    // d'ETS-DT-001 annexe A3-1, « Entité MIME contenant le fichier » : trois
    // en-têtes obligatoires, une ligne vide, le fichier en base 64.
    const { entetes, corps } = entite(clair);
    assert.deepEqual(entetes, [
      "Content-Type: Application/EDI-consent",
      "Content-Transfer-Encoding: BASE64",
      "Content-Description: IRISTEST/B2",
    ]);
    assert.equal(new TextDecoder().decode(corps), new TextDecoder().decode(contenu));
  });

  it("n'annonce aucun Content-Disposition, que l'annexe A3-1 ne prévoit pas", async () => {
    const flux = await chiffreur.chiffrer({
      nomFichier: "992521013_LOT-2026-001.b2",
      contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire, attendus: attendus(),
    });
    const clair = dechiffrer(flux.cmsDer, "cas_sans_nom.p7m");
    assert.doesNotMatch(clair.toString("latin1"), /Content-Disposition/i);
    // Le nom reste connu : il est dans la trace, pas dans l'entité.
    assert.equal(flux.trace.nomFichier, "992521013_LOT-2026-001.b2");
  });

  it("refuse une description qui ne soit pas « nature/norme »", async () => {
    // La compression est annoncée par le chiffreur lui-même : lui passer une
    // description déjà suffixée laisserait l'entité annoncer ce qu'elle ne
    // porte pas.
    for (const fausse of ["", "IRISTEST/B2/Z", "iris/b2", "IRIS B2"]) {
      await assert.rejects(
        () => chiffreur.chiffrer({
          nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: fausse,
          certificat: destinataire, attendus: attendus(),
        }),
        (e: unknown) => (e as ChiffrementRefuse).code === "description_invalide",
        `« ${fausse} » aurait dû être refusée`,
      );
    }
  });

  it("n'annonce aucune compression quand il n'y en a pas", async () => {
    const flux = await chiffreur.chiffrer({
      nomFichier: "x.b2",
      contenu,
      compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire,
      attendus: attendus(),
    });
    assert.equal(flux.suffixeDescription, "");
    assert.equal(flux.compresse, false);
  });

  it("tire une clé de session neuve à chaque appel", async () => {
    const a = await chiffreur.chiffrer({
      nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire, attendus: attendus(),
    });
    const b = await chiffreur.chiffrer({
      nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire, attendus: attendus(),
    });
    assert.notEqual(a.trace.vecteurInitialisation, b.trace.vecteurInitialisation);
    assert.notEqual(hex(a.cmsDer), hex(b.cmsDer));
  });

  it("rend un DER binaire, jamais du base 64", () => {
    // § 6.2.4 : « Chaque résultat du chiffrement constitue le document sous
    // forme binaire (pas d'encodage base 64 bits). »
    return chiffreur.chiffrer({
      nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire, attendus: attendus(),
    }).then((flux) => {
      assert.equal(flux.cmsDer[0], 0x30, "un objet CMS commence par une séquence DER");
      assert.ok(flux.base64.length > 0, "l'encodage base 64 appartient à la couche MIME");
    });
  });
});

describe("Compression", () => {
  const chiffreur = new ChiffreurCms();

  it("fait un aller-retour GZIP fidèle", async () => {
    const source = new TextEncoder().encode("A".repeat(5000) + "\nB".repeat(5000));
    const comprime = await compresserGzip(source);
    assert.ok(comprime.length < source.length, "un contenu répétitif doit se compresser");
    // RFC 1952 : le format GZIP commence par 0x1f 0x8b.
    assert.equal(comprime[0], 0x1f);
    assert.equal(comprime[1], 0x8b);
    assert.deepEqual(await decompresserGzip(comprime), source);
  });

  it("compresse AVANT de chiffrer, et OpenSSL retrouve le fichier", async () => {
    const source = new TextEncoder().encode("LIGNE B2 ".repeat(400));
    const flux = await chiffreur.chiffrer({
      nomFichier: "gros.b2",
      contenu: source,
      compresser: true, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire,
      attendus: attendus(),
    });

    assert.equal(flux.suffixeDescription, "/Z", "le troisième sous-champ annonce la compression");
    assert.ok(flux.trace.tailleCompressee !== null);
    assert.ok(flux.trace.tailleCompressee! < flux.trace.tailleClaire);

    const chemin = join(PKI!, "cas_comprime.p7m");
    writeFileSync(chemin, flux.cmsDer);
    const clair = execFileSync("openssl", [
      "cms", "-decrypt", "-inform", "DER", "-in", chemin,
      "-inkey", join(PKI!, "destinataire.key"),
      "-recip", join(PKI!, "destinataire.crt"),
    ]);

    // On retrouve l'entité MIME, qui annonce elle-même la compression, puis le
    // contenu compressé, puis la source.
    const { entetes, corps } = entite(clair);
    assert.ok(entetes.includes("Content-Description: IRISTEST/B2/Z"),
      "l'entité chiffrée doit annoncer la compression : c'est elle que le Frontal lit");
    assert.equal(flux.trace.descriptionContenu, "IRISTEST/B2/Z");
    assert.equal(corps[0], 0x1f, "le corps chiffré porte bien un flux GZIP");
    assert.deepEqual(await decompresserGzip(corps), source);
  });
});

describe("Refus", () => {
  const chiffreur = new ChiffreurCms();
  const contenu = new TextEncoder().encode("x");

  it("refuse de chiffrer vers un certificat révoqué", async () => {
    // § 6.2.4 : la vérification se fait AVANT de chiffrer. Rien ne doit être
    // produit.
    await assert.rejects(
      () =>
        chiffreur.chiffrer({
          nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
          certificat: revoque, attendus: attendus(),
        }),
      (erreur: unknown) => {
        assert.ok(erreur instanceof ChiffrementRefuse);
        assert.equal((erreur as ChiffrementRefuse).code, "certificat_refuse");
        assert.ok(
          (erreur as ChiffrementRefuse).echecs.some((e) => e.code === "non_revoque"),
          "le motif doit nommer la révocation",
        );
        return true;
      },
    );
  });

  it("refuse de chiffrer vers un certificat périmé", async () => {
    await assert.rejects(() =>
      chiffreur.chiffrer({
        nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
        certificat: perime, attendus: attendus(),
      }), ChiffrementRefuse);
  });

  it("sous dérogation, chiffre vers le périmé imposé que la liste ne nomme plus, et le dit", async () => {
    // Le certificat « révoqué » remis par le GIE le 15/09/2026 était périmé
    // depuis le 30/01/2026, et son AC l'avait retiré de sa liste.
    assert.ok(!lcr.revoques.has(perime.serie), "le périmé de laboratoire n'est pas dans la liste");
    const flux = await chiffreur.chiffrer({
      nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: perime, attendus: attendus(), derogationRevocation: "VALID-PTV-001 v1.06 § 6.9.1.2",
    });
    assert.match(flux.trace.derogationRevocation, /^VALID-PTV-001 v1\.06 § 6\.9\.1\.2 — périmé le 2020-01-01/);
  });

  it("la dérogation n'écarte pas les autres contrôles d'un périmé imposé", async () => {
    await assert.rejects(
      () =>
        chiffreur.chiffrer({
          nomFichier: "x.b2", contenu, compresser: false, descriptionContenu: "IRISTEST/B2",
          certificat: perime, derogationRevocation: "VALID-PTV-001 v1.06 § 6.9.1.2",
          attendus: attendus({ sujetAttendu: { C: "FR", O: "AUTRE", OU: "AUTRE" } }),
        }),
      (erreur: unknown) => {
        const codes = (erreur as ChiffrementRefuse).echecs.map((e) => e.code);
        assert.ok(codes.includes("objet_du_certificat"), codes.join());
        assert.ok(!codes.includes("validite_dates"), "la péremption est écartée, le sujet faux ne l'est pas");
        return true;
      },
    );
  });

  it("refuse un fichier au-delà de sept méga-octets", async () => {
    // RG_EM120. On dépasse le plafond avec un contenu incompressible pour que
    // la compression ne le ramène pas sous la limite.
    // `getRandomValues` plafonne à 65 536 octets par appel : on remplit par
    // blocs. Un contenu aléatoire est voulu — il ne se compresse pas, de sorte
    // que le plafond porte bien sur ce qui partirait.
    const enorme = new Uint8Array(TAILLE_MAXIMALE + 1024);
    for (let i = 0; i < enorme.length; i += 65536) {
      crypto.getRandomValues(enorme.subarray(i, Math.min(i + 65536, enorme.length)));
    }
    await assert.rejects(
      () =>
        chiffreur.chiffrer({
          nomFichier: "enorme.b2", contenu: enorme, compresser: false, descriptionContenu: "IRISTEST/B2",
          certificat: destinataire, attendus: attendus(),
        }),
      (erreur: unknown) => {
        assert.equal((erreur as ChiffrementRefuse).code, "taille_excessive");
        return true;
      },
    );
  });
});

describe("Traces de diagnostic", () => {
  it("consigne de quoi comprendre un refus sans rejouer l'envoi", async () => {
    const flux = await new ChiffreurCms().chiffrer({
      nomFichier: "x.b2",
      contenu: new TextEncoder().encode("x"),
      compresser: false, descriptionContenu: "IRISTEST/B2",
      certificat: destinataire,
      attendus: attendus(),
    });
    const t = flux.trace;
    assert.equal(t.certificatSerie, destinataire.serie);
    assert.match(t.certificatSujet, /CN=/);
    assert.equal(t.algorithmeContenu, "AES-128-CBC");
    assert.equal(t.algorithmeCle, "RSAES-PKCS1-v1_5");
    assert.equal(t.revocationVerifiee, true);
    assert.equal(t.vecteurInitialisation.length, 32, "seize octets, en hexadécimal");
    assert.ok(t.tailleChiffree > t.tailleClaire, "le chiffrement ajoute enveloppe et remplissage");
  });
});
