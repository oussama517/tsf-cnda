// =============================================================================
// DirectCndaSmtpTransport — remise du fichier B2 au Frontal CNDA.
//
// CE CODE N'A JAMAIS ÉTÉ EXÉCUTÉ CONTRE LE CNDA.
//
// Les paramètres réseau (serveur, port, authentification, boîte émettrice) ne
// figurent dans aucun document remis au projet, et le § 20 de la spécification
// les range parmi les informations à obtenir. Le client est donc écrit, mais il
// refuse de démarrer sans configuration complète, et son encapsulation est
// déclarée plutôt que supposée — voir `ENCAPSULATION` plus bas.
//
// Ce qu'il implémente : ESMTP avec EHLO, STARTTLS optionnel, AUTH LOGIN,
// enveloppe, DATA, et récupération de l'identifiant de file rendu par le
// serveur. Rien de plus : ni relance, ni file d'attente — la reprise appartient
// au journal des tentatives, en base.
// =============================================================================

import { ConnexionLignes, CRLF } from "./flux.ts";
import type { ChiffrementContenu, ConfigTransport, Environnement } from "./config.ts";
import type {
  CertificatSelectionne,
  EnveloppeSmtp,
  FichierB2,
  MessageRecu,
  RecuTransmission,
  ResolveurCertificat,
  TransportProvider,
} from "./transport.ts";
import { FichierMalForme, octetsTransmis } from "./transport.ts";
import { Pop3Mailbox } from "./pop3.ts";
import {
  ChiffrementRefuse,
  ChiffreurCms,
  type FluxChiffre,
  type FluxEnClair,
  preparerFluxEnClair,
} from "./chiffrement.ts";
import { depuisBase64 } from "./der.ts";
import { lireCertificat, lireListeRevocation } from "./x509.ts";

/**
 * MODE D'ENCAPSULATION — À CONFIRMER AUPRÈS DU CNDA.
 *
 * Le volet technique dit qu'« un envoi de fichier constitue un message SMTP »
 * mais ne décrit ni le sujet, ni le nommage, ni la façon dont le fichier est
 * porté. Le § 20 de la spécification range ces règles parmi les informations à
 * obtenir.
 *
 * Une seule forme est implémentée — pièce jointe base64 — et elle n'est
 * employée que si `SMTP_ENCAPSULATION` la nomme explicitement. Sans cette
 * variable, l'envoi échoue : mieux vaut ne rien envoyer qu'envoyer selon une
 * hypothèse.
 */
const ENCAPSULATION_SUPPORTEE = "piece_jointe_base64";

/**
 * Les profils où un flux NON chiffré part sous la forme de l'annexe A3-1.
 *
 *   * `GIE_VALIDATION` — les deux tests du § 6.9.2 de VALID-PTV-001 v1.06 ;
 *   * `CNDA_TEST` — volet technique CNDA Taxi rev2 § 1.2.5 : l'obligation de
 *     chiffrement « n'est pas à mettre en œuvre pour l'instant pour les flux
 *     taxis en Iris B2 ».
 *
 * `PRODUCTION` en est exclu délibérément : un flux réel non chiffré y reste
 * soumis à `SMTP_ENCAPSULATION`, donc refusé tant que la forme attendue n'a pas
 * été confirmée. L'exception est une exception de recette, pas un
 * assouplissement de l'envoi en clair. La fonction est exportée parce que c'est
 * la règle qui doit être éprouvée, pas la conversation SMTP qui la porte.
 */
export function encapsulationEnClairAutorisee(
  mode: ChiffrementContenu,
  environnement: Environnement,
): boolean {
  if (mode !== "aucun") return false;
  return environnement === "GIE_VALIDATION" || environnement === "CNDA_TEST";
}

export class DirectCndaSmtpTransport implements TransportProvider {
  readonly nom = "smtp_cnda" as const;

  readonly #config: ConfigTransport;
  readonly #certificatPour: ResolveurCertificat | null;

  // Champ explicite plutôt que propriété de paramètre : cette dernière est une
  // construction que le dépouillement de types de Node ne sait pas retirer, et
  // ce fichier doit pouvoir se charger hors de Deno pour être éprouvé.
  //
  // Le résolveur est INJECTÉ. Le transport n'a donc aucun moyen d'obtenir un
  // certificat par lui-même : pas de variable d'environnement à relire, pas de
  // source de repli. C'est ce qui rend la seconde source impossible plutôt
  // qu'improbable.
  constructor(config: ConfigTransport, certificatPour: ResolveurCertificat | null = null) {
    this.#config = config;
    this.#certificatPour = certificatPour;
  }

  get config(): ConfigTransport {
    return this.#config;
  }

  /** Capacités annoncées au dernier EHLO. Vide avant la première connexion. */
  #capacites = new Set<string>();

  async sendB2(fichier: FichierB2, enveloppe: EnveloppeSmtp): Promise<RecuTransmission> {
    // L'ENCAPSULATION N'EST PLUS UNE HYPOTHÈSE QUAND ON CHIFFRE.
    //
    // L'annexe A3-1 d'ETS-DT-001 décrit exactement l'enveloppe d'un message
    // chiffré : application/pkcs7-mime, smime-type=enveloped-data, nom
    // smime.p7m, transfert en BASE64. Le garde-fou n'a donc plus d'objet sur ce
    // chemin.
    //
    // Il en garde un sur la piste NON chiffrée, hors campagne : le volet
    // technique du CNDA n'en décrit pas la forme. Là, on continue de refuser de
    // deviner.
    //
    // Les profils de recette qui y ont droit, et eux seuls : la règle vit dans
    // `encapsulationEnClairAutorisee`, au-dessus.
    const enClairDeRecette = encapsulationEnClairAutorisee(
      this.#config.chiffrementContenu.mode,
      this.#config.environnement,
    );
    const encapsulation = Deno.env.get("SMTP_ENCAPSULATION");
    if (this.#config.chiffrementContenu.mode === "aucun"
        && !enClairDeRecette
        && encapsulation !== ENCAPSULATION_SUPPORTEE) {
      return {
        accepte: false,
        remoteMessageId: "",
        errorCode: "ENCAPSULATION_NON_CONFIRMEE",
        errorMessage:
          `SMTP_ENCAPSULATION doit valoir « ${ENCAPSULATION_SUPPORTEE} ». ` +
          `Les règles d'encapsulation et de nommage des fichiers n'ont pas été communiquées par le CNDA : ` +
          `aucun envoi ne part sur une hypothèse.`,
      };
    }

    // Le message est monté AVANT d'ouvrir la connexion. Un certificat refusé ne
    // doit pas laisser une session ouverte derrière lui, et ETS-DT-001 § 6.2.4
    // veut de toute façon que la vérification précède le chiffrement.
    let message: string;
    let chiffre: FluxChiffre | null = null;
    let selection: CertificatSelectionne | null = null;
    try {
      if (enClairDeRecette) {
        message = this.#message(
          fichier,
          enveloppe,
          await preparerFluxEnClair(octetsTransmis(fichier), this.#config.chiffrementContenu.compresser),
        );
      } else {
        const resultat = await this.chiffrerPourEnvoi(fichier, enveloppe);
        chiffre = resultat?.flux ?? null;
        selection = resultat?.selection ?? null;
        message = this.#message(fichier, enveloppe, chiffre);
      }
    } catch (erreur) {
      if (erreur instanceof ChiffrementRefuse) {
        return {
          accepte: false,
          remoteMessageId: "",
          errorCode: erreur.code.toUpperCase(),
          errorMessage: erreur.echecs.length > 0
            ? `${erreur.message} ${erreur.echecs.map((e) => e.message).join(" ")}`
            : erreur.message,
          // Même refusée, la tentative dit sur quoi elle a buté.
          certificat: {
            empreinte: "",
            serie: "",
            bal: enveloppe.recipientAddress,
            validation: `refusé : ${erreur.message}`,
            sourceRevocation: "",
          },
        };
      }
      const texte = erreur instanceof Error ? erreur.message : String(erreur);
      return {
        accepte: false,
        remoteMessageId: "",
        errorCode: erreur instanceof FichierMalForme ? "FICHIER" : "CHIFFREMENT",
        errorMessage: texte,
      };
    }

    let flux: ConnexionLignes | null = null;
    try {
      flux = await this.#ouvrir();
      await this.#attendre(flux, 220);

      await this.#commande(flux, `EHLO ${this.#config.smtp.expediteur.split("@")[1] ?? "localhost"}`, 250);

      if (this.#config.smtp.chiffrement === "starttls") {
        await this.#commande(flux, "STARTTLS", 220);
        flux.remplacerConn(
          await Deno.startTls(flux.conn as Deno.TcpConn, {
            hostname: this.#config.smtp.host,
          }),
        );
        await this.#commande(flux, `EHLO ${this.#config.smtp.expediteur.split("@")[1] ?? "localhost"}`, 250);
      }

      await this.#commande(flux, "AUTH LOGIN", 334);
      await this.#commande(flux, btoa(this.#config.smtp.username), 334);
      await this.#commande(flux, btoa(this.#config.smtp.password), 235);

      // ETS-DT-001 § 3.1 et § 4.1.6, même phrase aux deux endroits : « Un avis
      // de non-remise du message SMTP est SYSTÉMATIQUEMENT demandé au réseau de
      // messagerie (RFC 1891, 1893 et 1894). »
      //
      // Pour un « autres PS », cet avis n'est pas un confort : c'est la seule
      // preuve d'acheminement qui existe, puisqu'il n'y a pas d'ARL. Sans la
      // demande, le réseau n'a rien à quoi répondre, et un lot jamais remis
      // resterait indiscernable d'un lot en cours de liquidation.
      const dsn = this.#capacites.has("DSN");
      await this.#commande(
        flux,
        `MAIL FROM:<${this.#config.smtp.expediteur}>` + (dsn ? " RET=HDRS" : ""),
        250,
      );
      await this.#commande(
        flux,
        `RCPT TO:<${enveloppe.recipientAddress}>`
          + (dsn ? " NOTIFY=SUCCESS,FAILURE,DELAY" : ""),
        250,
      );

      if (!dsn) {
        // On n'échoue pas pour autant — le message part, et le refuser ferait
        // plus de mal que de bien. Mais l'absence doit se voir : elle explique
        // qu'aucun avis ne remonte, ce qui autrement passerait pour une panne
        // de la boîte de retour.
        console.warn(
          "Le serveur SMTP n'annonce pas l'extension DSN (RFC 1891) : aucun avis "
            + "de remise ni de non-remise ne sera émis. Pour un « autres PS », c'est "
            + "la seule preuve d'acheminement qui disparaît.",
        );
      }
      await this.#commande(flux, "DATA", 354);

      await flux.ecrire(message);
      // Le point sur une ligne seule termine les données. Toute ligne du corps
      // commençant par un point doit être doublée — c'est fait au montage.
      const accuse = await this.#commande(flux, ".", 250);

      await this.#commande(flux, "QUIT", 221);

      return {
        accepte: true,
        // Le serveur rend généralement son identifiant de file dans le 250.
        // On le conserve tel quel : c'est la seule trace côté distant.
        remoteMessageId: accuse.slice(0, 200),
        errorCode: "",
        errorMessage: "",
        certificat: selection === null ? undefined : {
          empreinte: selection.empreinte,
          serie: selection.serie,
          bal: selection.bal,
          // Le journal doit dire qu'un certificat révoqué a servi, et pourquoi :
          // sans cela, la tentative se lirait comme une faute.
          validation: chiffre?.trace.derogationRevocation
            ? `conforme hors révocation — ${chiffre.trace.derogationRevocation}`
            : "conforme",
          sourceRevocation: selection.sourceRevocation,
        },
      };
    } catch (erreur) {
      const message = erreur instanceof Error ? erreur.message : String(erreur);
      return {
        accepte: false,
        remoteMessageId: "",
        errorCode: "SMTP",
        errorMessage: message,
      };
    } finally {
      flux?.fermer();
    }
  }

  /**
   * La relève est l'affaire du client POP3, pas du client SMTP. Le
   * `TransportProvider` les réunit parce qu'un transporteur se choisit d'un
   * bloc : changer de transporteur change les deux sens.
   */
  pollReturns(): Promise<MessageRecu[]> {
    return new Pop3Mailbox(this.#config).relever();
  }

  async #ouvrir(): Promise<ConnexionLignes> {
    // Les capacités appartiennent à une connexion, pas à l'objet : les garder
    // d'un envoi à l'autre ferait croire à une extension que le serveur
    // n'annonce plus.
    this.#capacites.clear();
    const { host, port, chiffrement } = this.#config.smtp;
    const conn = chiffrement === "tls"
      ? await Deno.connectTls({ hostname: host, port })
      : await Deno.connect({ hostname: host, port });
    return new ConnexionLignes(conn);
  }

  async #commande(flux: ConnexionLignes, ligne: string, attendu: number): Promise<string> {
    await flux.ecrire(ligne + CRLF);
    return await this.#attendre(flux, attendu);
  }

  /**
   * Lit une réponse, en consommant les lignes de continuation.
   *
   * ESMTP répond « 250-EXTENSION » pour chaque capacité puis « 250 FIN ». Ne
   * lire qu'une ligne laisserait les suivantes dans le tampon et décalerait
   * tout le dialogue.
   */
  async #attendre(flux: ConnexionLignes, attendu: number): Promise<string> {
    let derniere = "";
    const lignes: string[] = [];
    for (;;) {
      derniere = await flux.lireLigne();
      lignes.push(derniere);
      if (derniere.length < 4 || derniere[3] !== "-") break;
    }
    // Les capacités ESMTP arrivent en lignes de continuation du 250 qui suit
    // EHLO. Les lire ici évite d'avoir à deviner ce que le serveur accepte.
    if (attendu === 250) {
      for (const l of lignes) {
        const mot = l.slice(4).trim().split(/[\s=]/)[0]?.toUpperCase();
        if (mot) this.#capacites.add(mot);
      }
    }
    const code = Number.parseInt(derniere.slice(0, 3), 10);
    if (code !== attendu) {
      throw new Error(`Réponse SMTP inattendue : « ${derniere} » (attendu ${attendu}).`);
    }
    return derniere;
  }

  /**
   * Chiffre le fichier, si la configuration le demande.
   *
   * Le certificat, les autorités et la liste de révocation viennent tous de la
   * configuration : ce transport n'en connaît aucun, et n'en fabrique aucun.
   */
  /**
   * Sélectionne le certificat, puis chiffre avec LUI.
   *
   * Publique à dessein : c'est le point où « le certificat choisi » et « le
   * certificat employé » doivent être le même, et cela mérite d'être vérifié en
   * test plutôt que constaté en campagne. Aucune socket n'est ouverte ici.
   */
  async chiffrerPourEnvoi(
    fichier: FichierB2,
    enveloppe: EnveloppeSmtp,
  ): Promise<{ flux: FluxChiffre; selection: CertificatSelectionne } | null> {
    const c = this.#config.chiffrementContenu;
    if (c.mode === "aucun") return null;

    if (!this.#certificatPour) {
      throw new ChiffrementRefuse(
        "resolveur_absent",
        "Le chiffrement est demandé mais aucun résolveur de certificat n'a été fourni au transport. " +
          "Le certificat vient de `app.certificat_chiffrement_actif()`, jamais de la configuration.",
      );
    }

    // L'adresse est celle que le FICHIER désigne : le certificat doit être
    // celui de l'organisme vers lequel le flux part, et non d'un autre.
    const selection = await this.#certificatPour(enveloppe.recipientAddress);

    if (!selection.retenu || !selection.derBase64) {
      throw new ChiffrementRefuse("certificat_indisponible", selection.motif);
    }

    const destinataire = lireCertificat(depuisBase64(selection.derBase64));
    const autorites = selection.autoritesBase64.map((b) => lireCertificat(depuisBase64(b)));
    const lcr = selection.crlBase64 === null
      ? null
      : lireListeRevocation(depuisBase64(selection.crlBase64));

    const flux = await new ChiffreurCms().chiffrer({
      nomFichier: fichier.filename,
      contenu: octetsTransmis(fichier),
      compresser: c.compresser,
      // ETS-DT-001 annexe A3-1 : l'entité chiffrée porte elle-même sa
      // description. Elle vient de l'enveloppe composée en base, jamais d'ici.
      descriptionContenu: enveloppe.contentDescription,
      certificat: destinataire,
      attendus: {
        sujetAttendu: c.sujetAttendu,
        adresseDestinataire: enveloppe.recipientAddress,
        autorites,
        listeRevocation: lcr,
        // L'IGC OSI de test signe en SHA-1 : toléré sous le profil
        // GIE_VALIDATION, et nulle part ailleurs.
        admettreSha1: this.#config.environnement === "GIE_VALIDATION",
      },
      // Absente, sauf pour les tests 6.9.1.2 et 6.9.1.4 : c'est la base qui la
      // pose, avec le certificat imposé, et nulle part ailleurs.
      derogationRevocation: selection.derogationRevocation,
    });

    return { flux, selection };
  }

  #message(fichier: FichierB2, enveloppe: EnveloppeSmtp, chiffre: FluxChiffre | FluxEnClair | null): string {
    // La lecture d'environnement est le seul morceau qui appartienne à Deno :
    // elle reste ici, et le montage lui-même est une fonction pure, éprouvable
    // sans ouvrir de socket ni disposer d'un environnement.
    const brutSupplementaires = Deno.env.get("SMTP_ENTETES_SUPPLEMENTAIRES");
    return monterMessage(
      this.#config.smtp.expediteur,
      fichier,
      enveloppe,
      chiffre,
      brutSupplementaires ? JSON.parse(brutSupplementaires) as Record<string, string> : {},
    );
  }
}

/**
 * Le message SMTP, monté au caractère près.
 *
 * Fonction pure et exportée à dessein : c'est l'enveloppe que le Frontal lira,
 * et elle mérite d'être vérifiée en test plutôt que constatée en campagne.
 *
 * `flux` : l'objet chiffré ; le flux en clair des tests § 6.9.2, préparé sous
 * GIE_VALIDATION ; ou rien — la piste non chiffrée hors campagne.
 */
export function monterMessage(
  expediteur: string,
  fichier: FichierB2,
  enveloppe: EnveloppeSmtp,
  flux: FluxChiffre | FluxEnClair | null,
  entetesSupplementaires: Record<string, string> = {},
): string {
    const chiffre = flux !== null && !("enClair" in flux) ? flux : null;
    const enClair = flux !== null && "enClair" in flux ? flux : null;
    const frontiere = `----tsf-${fichier.sha256.slice(0, 24)}`;
    const base64 = btoa(String.fromCharCode(...octetsTransmis(fichier)));
    const lignes64 = base64.match(/.{1,76}/g) ?? [];

    // Le sujet vient de la base, pas d'un gabarit d'environnement. C'est un
    // identifiant structuré au profil « autres PS » — ETS-DT-001 § 4.1.6.1 —
    // et la clé par laquelle les avis et les retours se rattachent. Le
    // recomposer ici en ferait une seconde source.
    const sujet = enveloppe.subject;

    const supplementaires: string[] = [];
    for (const [nom, valeur] of Object.entries(entetesSupplementaires)) {
      // Un en-tête ne s'écrit que sur une ligne : une valeur multiligne
      // couperait le message en deux et ferait rejeter le flux.
      supplementaires.push(`${nom}: ${String(valeur).replace(/[\r\n]+/g, " ")}`);
    }

    // ETS-DT-001 § 4.1.6.1 : « L'identifiant du logiciel de chiffrement doit
    // figurer dans l'en-tête SMTP », sous la forme « X-SV_CHIFFREMENT ». Tant
    // que le GIE ne l'a pas attribué, l'en-tête est OMIS — présent mais creux,
    // il vaudrait moins que son absence, et le journal refuse de toute façon
    // d'enregistrer un envoi réel dans cet état.
    const chiffrement = enveloppe.encryptionSoftwareId
      ? [`X-SV_CHIFFREMENT: ${enveloppe.encryptionSoftwareId}`]
      : [];

    const communs = [
      `From: <${expediteur}>`,
      `To: <${enveloppe.recipientAddress}>`,
      `Subject: ${sujet}`,
      `Date: ${new Date().toUTCString()}`,
      `Message-ID: <${enveloppe.compostage}@${expediteur.split("@")[1] ?? "tsf"}>`,
      "MIME-Version: 1.0",
      // § 4.1.6.1 : nature et norme de l'objet transporté. C'est ce champ, et
      // lui seul, qui distingue un flux de test d'un flux réel (§ 6.3.2). Le
      // troisième sous-champ « /Z » suit la compression réellement appliquée —
      // l'annoncer à tort vaut un message de service 1031.
      `Content-Description: ${enveloppe.contentDescription}${
        flux ? flux.suffixeDescription : ""
      }`,
      ...chiffrement,
      ...supplementaires,
    ];

    // === Le message chiffré, annexe A3-1 « cas 2 : single part » ===========
    //
    // « L'objet CMS est encapsulé dans une entité S/MIME ; celle-ci peut avoir
    // une structure multipart ou single part » (§ 4.1.5). La forme simple
    // convient : « le message SMTP ne doit contenir qu'une et une seule entité
    // S/MIME », et un multipart ne servirait qu'à en compliquer la lecture.
    if (chiffre) {
      const entetes = [
        ...communs,
        "Content-Type: application/pkcs7-mime; smime-type=enveloped-data; name=smime.p7m",
        "Content-Transfer-Encoding: BASE64",
        "Content-Disposition: attachment; Filename=smime.p7m",
        "",
      ];
      return [...entetes, ...chiffre.base64.split("\r\n"), ""]
        .map((l) => (l.startsWith(".") ? "." + l : l))
        .join(CRLF) + CRLF;
    }

    // === Le message NON chiffré des tests § 6.9.2 de VALID-PTV-001 ==========
    //
    // ETS-DT-001 § 4.1.5 sans ses étapes 2 et 3 : l'entité MIME de l'annexe
    // A3-1, « single part » — ses en-têtes sont ceux du message. Content-Type
    // « Application/EDI-consent », dont tout écart vaut un 1040 ; BASE64 ; la
    // description, « /Z » compris, déjà posée plus haut. Aucun
    // Content-Disposition : l'annexe n'en prévoit pas.
    if (enClair) {
      const entetes = [
        ...communs,
        "Content-Type: Application/EDI-consent",
        "Content-Transfer-Encoding: BASE64",
        "",
      ];
      return [...entetes, ...enClair.base64.split("\r\n"), ""]
        .map((l) => (l.startsWith(".") ? "." + l : l))
        .join(CRLF) + CRLF;
    }

    // === La piste non chiffrée hors campagne ================================
    //
    // Sa forme n'est pas décrite par le volet technique du CNDA : c'est
    // pourquoi `SMTP_ENCAPSULATION` doit la nommer explicitement avant qu'un
    // envoi parte par ce chemin.
    const entetes = [
      ...communs,
      `Content-Type: multipart/mixed; boundary="${frontiere}"`,
      "",
      `--${frontiere}`,
      "Content-Type: application/octet-stream",
      "Content-Transfer-Encoding: base64",
      `Content-Disposition: attachment; filename="${fichier.filename}"`,
      "",
    ];

    return [...entetes, ...lignes64, "", `--${frontiere}--`, ""]
      .map((l) => (l.startsWith(".") ? "." + l : l))
      .join(CRLF) + CRLF;
  }


/**
 * MockCndaTransport — le cycle complet sans le GIE.
 *
 * Il ne contourne rien : le contrôle avant envoi, le journal, l'import des
 * retours, le classement, le rattachement et les statuts sont ceux du
 * transport réel. Seul le contenu du réseau est fabriqué.
 *
 * LES SCÉNARIOS VIVENT EN BASE, PAS ICI.
 *
 * `mock_cnda_send()` et `mock_cnda_return()` sont écrites en SQL, où les tests
 * tournent — la suite 27 les éprouve toutes les huit. Ce transport ne fait que
 * les appeler : deux implémentations d'un même simulateur finiraient par
 * diverger, et c'est celle qu'on ne teste pas qui mentirait.
 *
 * TODO_GIE_VALIDATION — le CONTENU des retours simulés est vraisemblable, pas
 * officiel. Ce que le mock éprouve est le cycle, jamais la forme des fichiers.
 */
export class MockCndaTransport implements TransportProvider {
  readonly nom = "mock" as const;

  readonly #appelerRpc: (nom: string, params: Record<string, unknown>) => Promise<unknown>;

  constructor(appelerRpc: (nom: string, params: Record<string, unknown>) => Promise<unknown>) {
    this.#appelerRpc = appelerRpc;
  }

  async sendB2(fichier: FichierB2, _enveloppe: EnveloppeSmtp): Promise<RecuTransmission> {
    // Le scénario se choisit par configuration : un mock qui déciderait seul de
    // réussir ou d'échouer ne serait pas reproductible.
    const scenario = Deno.env.get("MOCK_SCENARIO_ENVOI") ?? "succes";
    try {
      const ligne = await this.#appelerRpc("mock_cnda_send", {
        p_batch_id: fichier.batchId,
        p_scenario: scenario,
        p_idempotency_key: `mock-${fichier.sha256.slice(0, 16)}`,
      }) as { status: string; remote_message_id: string; error_code: string; error_message: string };

      return {
        accepte: ligne.status === "accepte",
        remoteMessageId: ligne.remote_message_id ?? "",
        errorCode: ligne.error_code ?? "",
        errorMessage: ligne.error_message ?? "",
      };
    } catch (erreur) {
      const message = erreur instanceof Error ? erreur.message : String(erreur);
      return { accepte: false, remoteMessageId: "", errorCode: "MOCK", errorMessage: message };
    }
  }

  /**
   * La relève simulée ne rend rien : les retours sont fabriqués en base par
   * `mock_cnda_return()`, qui les enregistre directement. Rendre ici des
   * messages que l'appelant réimporterait les créerait en double.
   */
  pollReturns(): Promise<MessageRecu[]> {
    return Promise.resolve([]);
  }
}

/**
 * Transport d'attente : le fichier quitte l'application par un export, et part
 * depuis un poste raccordé au Réseau SESAM-Vitale.
 *
 * Ce n'est pas un bouchon. C'est la façon dont les flux partent aujourd'hui, et
 * elle reste valable : le journal des tentatives enregistre l'export comme une
 * transmission, avec son empreinte et son horodatage.
 */
export class ExportManuelTransport implements TransportProvider {
  readonly nom = "manuel" as const;

  sendB2(fichier: FichierB2, _enveloppe: EnveloppeSmtp): Promise<RecuTransmission> {
    return Promise.resolve({
      accepte: true,
      remoteMessageId: `export-manuel:${fichier.fileId}`,
      errorCode: "",
      errorMessage: "",
    });
  }

  pollReturns(): Promise<MessageRecu[]> {
    // Une boîte relevée à la main ne se relève pas toute seule : les retours
    // entrent par l'import, écran ou API.
    return Promise.resolve([]);
  }
}
