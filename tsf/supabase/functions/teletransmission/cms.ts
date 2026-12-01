// =============================================================================
// L'objet CMS chiffré — RFC 5652, tel qu'ETS-DT-001 § 6.2.1 le demande.
//
// LA STRUCTURE, ET POURQUOI ELLE EST CELLE-LÀ
//
//   ContentInfo
//     contentType : id-envelopedData
//     content [0] EnvelopedData
//       version : 0
//       recipientInfos : SET OF KeyTransRecipientInfo
//         version : 0
//         rid : issuerAndSerialNumber
//         keyEncryptionAlgorithm : rsaEncryption
//         encryptedKey : la clé de session, chiffrée pour ce destinataire
//       encryptedContentInfo
//         contentType : id-data
//         contentEncryptionAlgorithm : aes128-CBC, paramètre = vecteur d'init
//         encryptedContent [0] : le contenu chiffré
//
// « Le chiffrement des messages s'effectue en utilisant l'algorithme AES-128 en
// mode CBC (clé de session de 128 bits) ; la clé de session est chiffrée avec
// la clé publique RSA du destinataire (clé publique de 2048 bits). »
//
// § 4.1.5 ajoute deux conditions dont on ne s'écarte pas : l'entité MIME « doit
// être chiffrée une seule fois et NE DOIT PAS ÊTRE SIGNÉE ». Ce module ne sait
// donc pas signer, et c'est délibéré — il n'y a rien à désactiver par erreur.
//
// Le message « peut être chiffré vers plusieurs destinataires. Dans ce cas, il
// est conseillé que le 1er destinataire soit la BAL de l'Assurance Maladie ».
// L'ordre des destinataires est donc celui qu'on nous donne, jamais réordonné.
//
// § 6.2.4 : « Chaque résultat du chiffrement constitue le document sous forme
// binaire (pas d'encodage base 64 bits). » La sortie de ce module est donc du
// DER brut ; l'encodage en base 64 appartient à la couche MIME, un cran plus
// haut.
// =============================================================================

import {
  concat,
  contexteExplicite,
  contexteImplicite,
  integer,
  octetString,
  oid,
  sequence,
  set,
} from "./der.ts";
import { chiffrerRsaPkcs1v15, lireClePubliqueRsa } from "./rsa.ts";
import type { Certificat } from "./x509.ts";

const OID_ENVELOPED_DATA = "1.2.840.113549.1.7.3";
const OID_DATA = "1.2.840.113549.1.7.1";
const OID_RSA_ENCRYPTION = "1.2.840.113549.1.1.1";
const OID_AES_128_CBC = "2.16.840.1.101.3.4.1.2";

export interface ObjetChiffre {
  /** L'objet CMS complet, en DER binaire. */
  readonly der: Uint8Array;
  /** Le vecteur d'initialisation employé, pour le journal de diagnostic. */
  readonly vecteurInitialisation: Uint8Array;
  /** Les destinataires, dans l'ordre où ils ont été chiffrés. */
  readonly destinataires: string[];
}

/**
 * Chiffre un contenu pour un ou plusieurs destinataires.
 *
 * La clé de session est tirée au sort À CHAQUE APPEL. La réemployer d'un
 * message à l'autre reviendrait à chiffrer deux fois avec le même secret, ce
 * qui n'est pas un raccourci mais une faute.
 */
export async function chiffrerCms(
  contenu: Uint8Array,
  destinataires: Certificat[],
): Promise<ObjetChiffre> {
  if (destinataires.length === 0) {
    throw new Error("un objet CMS chiffré s'adresse à au moins un destinataire");
  }

  // AES-128 : seize octets de clé, seize de vecteur d'initialisation.
  const cleSession = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(16));

  const cle = await crypto.subtle.importKey("raw", cleSession, { name: "AES-CBC" }, false, [
    "encrypt",
  ]);
  // Le remplissage PKCS#7 est celui qu'attend CBC en CMS ; Web Crypto l'applique
  // sans qu'on ait à le poser.
  const chiffre = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-CBC", iv }, cle, contenu),
  );

  const recipientInfos = destinataires.map((destinataire) => {
    // RFC 5652 : l'identifiant d'algorithme `rsaEncryption` désigne
    // RSAES-PKCS1-v1_5. C'est ce que fait toute implémentation de référence, et
    // ce que le déchiffrement du frontal attendra. Calculé sans `node:crypto`,
    // que le moteur Deno de Supabase Edge refuse (voir rsa.ts).
    const cleChiffree = chiffrerRsaPkcs1v15(lireClePubliqueRsa(destinataire.clePubliqueDer), cleSession);

    return sequence(
      integer(0),
      sequence(destinataire.emetteurDer, destinataire.serieBrut),
      sequence(oid(OID_RSA_ENCRYPTION), nulExplicite()),
      octetString(cleChiffree),
    );
  });

  const encryptedContentInfo = sequence(
    oid(OID_DATA),
    sequence(oid(OID_AES_128_CBC), octetString(iv)),
    // `encryptedContent` est un `[0] IMPLICIT OCTET STRING` : le contenu y est
    // posé nu, sans nouvelle étiquette de chaîne d'octets.
    contexteImplicite(0, chiffre),
  );

  const envelopedData = sequence(
    integer(0),
    set(...recipientInfos),
    encryptedContentInfo,
  );

  return {
    der: sequence(oid(OID_ENVELOPED_DATA), contexteExplicite(0, envelopedData)),
    vecteurInitialisation: iv,
    destinataires: destinataires.map((d) => d.sujet.CN ?? d.serie),
  };
}

/**
 * Le paramètre NULL de `rsaEncryption`.
 *
 * RFC 3370 § 4.2.1 le veut présent et vide. L'omettre produit un objet que
 * certaines implémentations acceptent et d'autres refusent — ce qui est la
 * pire des situations, puisque l'écart ne se voit qu'en face du frontal.
 */
function nulExplicite(): Uint8Array {
  return concat(Uint8Array.from([0x05, 0x00]));
}
