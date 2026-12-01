// =============================================================================
// La couture de transport.
//
// POURQUOI UNE INTERFACE ALORS QU'IL N'Y A QU'UNE IMPLÉMENTATION
//
// Parce que la seconde est déjà prévisible. Aujourd'hui le fichier part en
// direct vers le Frontal CNDA ; demain il pourra passer par un OCT, ou par le
// canal de production, dont les paramètres ne seront pas les mêmes.
//
// Le moteur B2 ne connaît que cette interface. Il ne sait pas ce qu'est SMTP,
// et il n'a pas à l'apprendre : ajouter un transporteur ne doit toucher ni la
// génération du fichier, ni le journal, ni les statuts.
// =============================================================================

/** Le fichier tel que le serveur l'a figé, prêt à partir. */
export interface FichierB2 {
  readonly batchId: string;
  readonly filename: string;
  readonly content: string;
  readonly sha256: string;
  /** Identification de fichier, type 000 positions 50-55. */
  readonly fileId: string;
  readonly recordCount: number;
}

/** Longueur d'un enregistrement B2, type 000 positions 83-85. */
export const LONGUEUR_ENREGISTREMENT = 128;

/** Un fichier dont un enregistrement n'a pas 128 octets ne part pas. */
export class FichierMalForme extends Error {
  constructor(message: string) {
    super(message);
    this.name = "FichierMalForme";
  }
}

/**
 * Les octets qui partent : les enregistrements de 128 octets BOUT À BOUT.
 *
 * Le fichier est conservé en base un enregistrement par ligne, pour rester
 * lisible et se découper en SQL. Sur le fil, il n'y a pas de séparateur : le
 * 15/09/2026, le frontal de Validation a rejeté un fichier ainsi découpé —
 * message de service 2030 « Erreur de séquencement dans les types »,
 * OFFSET=128, type d'enregistrement illisible : le saut de ligne. ETS-DT-003
 * [RG_MLc619] le confirme en creux : le type F porte des octets bruts, 0x00
 * compris, qu'aucun séparateur de ligne ne saurait délimiter.
 *
 * L'empreinte du journal reste celle du fichier conservé : les octets transmis
 * s'en déduisent sans ambiguïté.
 */
export function octetsTransmis(fichier: FichierB2): Uint8Array {
  const texte = fichier.content.replace(/\r?\n$/, "");
  const enregistrements = texte === "" ? [] : texte.split(/\r?\n/);
  const encodeur = new TextEncoder();
  const morceaux = enregistrements.map((e) => encodeur.encode(e));
  const fautif = morceaux.findIndex((m) => m.length !== LONGUEUR_ENREGISTREMENT);
  if (morceaux.length === 0 || fautif >= 0) {
    throw new FichierMalForme(
      morceaux.length === 0
        ? `${fichier.filename} : aucun enregistrement.`
        : `${fichier.filename} : l'enregistrement n° ${fautif + 1} fait ${morceaux[fautif].length} octets, ` +
          `la norme en veut ${LONGUEUR_ENREGISTREMENT}. Rien n'est parti.`,
    );
  }
  const octets = new Uint8Array(morceaux.length * LONGUEUR_ENREGISTREMENT);
  morceaux.forEach((m, i) => octets.set(m, i * LONGUEUR_ENREGISTREMENT));
  return octets;
}

/**
 * Ce qu'un transport rend après une tentative.
 *
 * `accepte` signifie que le transport a pris le message. Rien de plus : ni que
 * le Frontal l'a accepté, ni que l'Assurance Maladie a liquidé les factures.
 * Ces deux réponses-là arrivent par la boîte de retour, jamais ici.
 */
export interface RecuTransmission {
  readonly accepte: boolean;
  readonly remoteMessageId: string;
  readonly errorCode: string;
  readonly errorMessage: string;
  /**
   * Ce sur quoi le chiffrement a reposé, pour cet envoi précisément.
   *
   * Absent quand rien n'a été chiffré. Présent même en cas de refus : savoir
   * QUEL certificat a été écarté vaut mieux que savoir qu'un certificat l'a été.
   */
  readonly certificat?: {
    readonly empreinte: string;
    readonly serie: string;
    readonly bal: string;
    readonly validation: string;
    readonly sourceRevocation: string;
  };
}

/**
 * Le certificat retenu par `app.certificat_chiffrement_actif()`.
 *
 * Le transport ne choisit pas : il demande. La règle vit en base, en un seul
 * endroit, et l'écran d'état interroge la même.
 */
export interface CertificatSelectionne {
  readonly certificateId: string | null;
  readonly derBase64: string | null;
  readonly autoritesBase64: string[];
  readonly crlBase64: string | null;
  readonly empreinte: string;
  readonly serie: string;
  readonly bal: string;
  readonly sourceRevocation: string;
  readonly retenu: boolean;
  readonly motif: string;
  /**
   * Présent pour un seul usage : les tests 6.9.1.2 et 6.9.1.4 de VALID-PTV-001
   * v1.06, qui imposent de chiffrer avec le certificat révoqué fourni par le
   * GIE pour provoquer un message de service 4000. Le texte cite le
   * paragraphe. Seul `gie_campaign_certificat_impose()` le pose ; le sélecteur
   * ordinaire ne le pose jamais.
   */
  readonly derogationRevocation?: string;
}

/** Ce que le transport reçoit pour obtenir un certificat : une fonction, pas une table. */
export type ResolveurCertificat = (adresse: string) => Promise<CertificatSelectionne>;

/** Un message relevé dans la boîte, encore inanalysé. */
export interface MessageRecu {
  /** Identifiant distant, quand le protocole en fournit un (UIDL en POP3). */
  readonly remoteId: string;
  readonly filename: string;
  readonly rawContent: string;
  /**
   * Subject, In-Reply-To, Content-Description… — ce par quoi la base reconnaît
   * un message de service (ETS-DT-001 RG_PR600 à 602). Absent quand le
   * transport n'en a pas : le classement retombe alors sur le nom de fichier.
   */
  readonly entetes?: Readonly<Record<string, string>>;
}

/**
 * L'enveloppe SMTP, composée EN BASE.
 *
 * Le sujet, la description de contenu et l'adresse du destinataire ne sont pas
 * des réglages : ce sont des dérivés du fichier, et les recomposer ici en
 * ferait une seconde source. `b2_smtp_envelope()` est la seule.
 */
export interface EnveloppeSmtp {
  /** `IR/exercice/compostage/nnnnn` — ETS-DT-001 § 4.1.6.1. */
  readonly subject: string;
  readonly compostage: string;
  /** `IRIS/B2`, `IRIS/B2/Z`, ou leurs variantes de test — § 6.3.2. */
  readonly contentDescription: string;
  /** `XXYYY@YYY.XX.rss.fr` — § 4.1.3. */
  readonly recipientAddress: string;
  readonly isTest: boolean;
  /** Vide tant que le GIE ne l'a pas attribué. L'en-tête est alors omis. */
  readonly encryptionSoftwareId: string;
}

export interface TransportProvider {
  /**
   * Le nom écrit au journal. `mock` est une valeur à part entière, et non un
   * drapeau : le dossier de conformité ne doit pas pouvoir présenter une
   * transmission simulée comme une transmission réelle, fût-ce par mégarde.
   */
  readonly nom: "manuel" | "smtp_cnda" | "mock";
  /** Remet le fichier au transport. Ne lève pas : les échecs se journalisent. */
  sendB2(fichier: FichierB2, enveloppe: EnveloppeSmtp): Promise<RecuTransmission>;
  /** Relève la boîte de retour. Le tri et le rattachement se font en base. */
  pollReturns(): Promise<MessageRecu[]>;
}
