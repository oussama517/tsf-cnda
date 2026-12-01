// =============================================================================
// Configuration de la télétransmission CNDA.
//
// AUCUNE VALEUR PAR DÉFAUT, ET C'EST LE POINT ESSENTIEL.
//
// Les paramètres réseau du CNDA — serveur, port, identifiants de la boîte
// émettrice, boîte de retour — ne figurent dans aucun document remis au projet.
// Une valeur par défaut serait une invention, et une invention qui part sur le
// Réseau SESAM-Vitale est une invention qui se voit.
//
// Chaque lecture échoue donc bruyamment si la variable manque. Le service
// refuse de démarrer plutôt que de tenter un envoi vers nulle part.
// =============================================================================

// TODO_GIE_VALIDATION — AUCUN DE CES PARAMÈTRES N'EST CONNU.
//
// Serveur SMTP, port, authentification, chiffrement attendu, boîte émettrice,
// coordonnées de la boîte de retour : le GIE SESAM-Vitale ne les a pas encore
// communiqués. Ce sont des points de configuration, dont les valeurs viendront
// du GIE et de lui seul.
//
// L'ADRESSE DU DESTINATAIRE N'EN FAIT PLUS PARTIE. ETS-DT-001 § 4.1.3 la fait
// CALCULER — « XXYYY@YYY.XX.rss.fr », le grand régime en position 34-35 du type
// 000 et l'organisme en position 17-19 du type 1 — et `b2_smtp_envelope()` la
// compose depuis le fichier lui-même. La configurer en ferait une seconde
// source, libre de diverger de ce que le fichier annonce.

/**
 * `GIE_VALIDATION` : le frontal de test du service Validation du GIE, celui de
 * la campagne VALID-PTV-001 v1.06. Distinct de `CNDA_TEST` à dessein — les
 * envois de campagne l'exigent, et un déploiement réglé pour la recette CNDA ne
 * peut donc pas en émettre par mégarde.
 */
export type Environnement = "CNDA_TEST" | "GIE_VALIDATION" | "PRODUCTION";

export interface ConfigTransport {
  readonly environnement: Environnement;
  readonly smtp: {
    readonly host: string;
    readonly port: number;
    readonly username: string;
    readonly password: string;
    /** Adresse de la boîte émettrice, telle qu'elle figure en en-tête `From`. */
    readonly expediteur: string;
    readonly chiffrement: ModeChiffrement;
  };
  readonly pop3: {
    readonly host: string;
    readonly port: number;
    readonly username: string;
    readonly password: string;
    readonly chiffrement: ModeChiffrement;
    /**
     * Un message relevé est-il supprimé de la boîte ?
     *
     * Faux par défaut serait déjà un choix ; il n'y a donc pas de défaut. En
     * recette on garde tout — les preuves du dossier de conformité sont dans
     * cette boîte autant que dans la base.
     */
    readonly supprimerApresReleve: boolean;
  };
  readonly chiffrementContenu: ConfigChiffrement;
}

/**
 * Le volet technique § 1.2.5 précise que le chiffrement de transport s'applique
 * « sauf indication contraire », et que l'obligation « n'est pas à mettre en
 * œuvre pour l'instant pour les flux taxis en Iris B2 ». Cette exception vaut
 * pour la recette et pour elle seule : le mode reste donc déclaré, jamais
 * supposé.
 */
export type ModeChiffrement = "aucun" | "starttls" | "tls";

/**
 * Le chiffrement DE CONTENU, à ne pas confondre avec le précédent.
 *
 * `ModeChiffrement` ci-dessus désigne la sécurisation du CANAL SMTP. Celui-ci
 * désigne le chiffrement de transport SESAM-Vitale — AES-128-CBC sous enveloppe
 * RSA, objet CMS — qu'ETS-DT-001 § 4 déclare obligatoire « qu'il s'agisse de
 * messages réels ou de test ».
 *
 * `aucun` reste une valeur légitime : VALID-PTV-001 § 6.9.2 prévoit pour les
 * « autres PS » deux tests en flux NON chiffrés, et c'est la piste sur laquelle
 * le passage CNDA taxi peut se jouer. Ce n'est donc pas un défaut de
 * configuration, c'est un choix — qui doit être fait explicitement.
 */
export type ChiffrementContenu = "aucun" | "cms";

/**
 * Ce qui reste ici du chiffrement.
 *
 * LE CERTIFICAT N'Y EST PLUS. Il vit au référentiel, dans `gie_certificates`,
 * et le transport l'obtient par `app.certificat_chiffrement_actif()` — la même
 * fonction que l'écran d'état. Le configurer ici en ferait une seconde source,
 * libre de diverger de ce qui est affiché.
 *
 * Ne restent que des choix d'exploitation : chiffrer ou non, compresser ou non,
 * et ce qu'on attend du champ Objet — cette dernière valeur pouvant différer
 * entre validation et production sans qu'aucune ne fasse autorité sur l'autre.
 */
export interface ConfigChiffrement {
  readonly mode: ChiffrementContenu;
  /** Composantes attendues du champ Objet, en JSON. */
  readonly sujetAttendu: Record<string, string>;
  /** Compresser avant de chiffrer. RG_EM120 le conseille, sans l'imposer. */
  readonly compresser: boolean;
}

class ConfigurationManquante extends Error {
  constructor(readonly variable: string) {
    super(
      `La variable d'environnement ${variable} n'est pas définie. ` +
        `Les paramètres de télétransmission viennent du CNDA : ils ne sont ni devinés, ni codés en dur.`,
    );
    this.name = "ConfigurationManquante";
  }
}

function requis(nom: string): string {
  const valeur = Deno.env.get(nom);
  if (valeur === undefined || valeur.trim() === "") {
    throw new ConfigurationManquante(nom);
  }
  return valeur;
}

function requisEntier(nom: string): number {
  const brut = requis(nom);
  const valeur = Number.parseInt(brut, 10);
  if (!Number.isInteger(valeur) || valeur <= 0 || valeur > 65535) {
    throw new Error(`${nom} doit être un numéro de port valide, reçu « ${brut} ».`);
  }
  return valeur;
}

function requisChiffrement(nom: string): ModeChiffrement {
  const brut = requis(nom).toLowerCase();
  if (brut === "aucun" || brut === "starttls" || brut === "tls") return brut;
  throw new Error(
    `${nom} doit valoir « aucun », « starttls » ou « tls », reçu « ${brut} ».`,
  );
}

function requisChiffrementContenu(nom: string): ChiffrementContenu {
  const brut = requis(nom).toLowerCase();
  if (brut === "aucun" || brut === "cms") return brut;
  throw new Error(
    `${nom} doit valoir « aucun » ou « cms », reçu « ${brut} ». ` +
      `« aucun » correspond à la piste non chiffrée de VALID-PTV-001 § 6.9.2 ; ` +
      `ce n'est pas un défaut de configuration, mais un choix qui doit être fait.`,
  );
}

function requisBooleen(nom: string): boolean {
  const brut = requis(nom).toLowerCase();
  if (["1", "true", "oui"].includes(brut)) return true;
  if (["0", "false", "non"].includes(brut)) return false;
  throw new Error(`${nom} doit valoir oui ou non, reçu « ${brut} ».`);
}

export function chargerConfig(): ConfigTransport {
  const environnement = requis("TELETRANSMISSION_ENV");
  if (environnement !== "CNDA_TEST" && environnement !== "GIE_VALIDATION" && environnement !== "PRODUCTION") {
    throw new Error(
      `TELETRANSMISSION_ENV doit valoir CNDA_TEST, GIE_VALIDATION ou PRODUCTION, reçu « ${environnement} ».`,
    );
  }

  return {
    environnement,
    smtp: {
      host: requis("SMTP_HOST"),
      port: requisEntier("SMTP_PORT"),
      username: requis("SMTP_USERNAME"),
      password: requis("SMTP_PASSWORD"),
      expediteur: requis("SMTP_EXPEDITEUR"),
      chiffrement: requisChiffrement("SMTP_CHIFFREMENT"),
    },
    pop3: {
      host: requis("POP3_HOST"),
      port: requisEntier("POP3_PORT"),
      username: requis("POP3_USERNAME"),
      password: requis("POP3_PASSWORD"),
      chiffrement: requisChiffrement("POP3_CHIFFREMENT"),
      supprimerApresReleve: requisBooleen("POP3_SUPPRIMER_APRES_RELEVE"),
    },
    chiffrementContenu: chargerChiffrement(),
  };
}

/**
 * Le chiffrement de contenu.
 *
 * En mode « aucun », rien d'autre n'est demandé : exiger un certificat pour ne
 * pas s'en servir n'aurait pas de sens. En mode « cms », tout est exigé, et
 * l'absence d'un seul élément empêche le démarrage — un chiffrement à moitié
 * configuré partirait vers un destinataire qu'on n'a pas vérifié.
 */
function chargerChiffrement(): ConfigChiffrement {
  const mode = requisChiffrementContenu("CHIFFREMENT_CONTENU");
  if (mode === "aucun") {
    return { mode, sujetAttendu: {}, compresser: false };
  }

  const sujetAttendu = lireSujetAttendu(requis("CHIFFREMENT_SUJET_ATTENDU"));
  return { mode, sujetAttendu, compresser: requisBooleen("CHIFFREMENT_COMPRESSION") };
}

/**
 * Les composantes attendues du champ Objet, depuis leur forme JSON.
 *
 * Exportée : l'acquisition d'un certificat dans l'annuaire (VALID-PTV-001
 * § 5.5) juge le sujet sur les MÊMES valeurs que le chiffrement. Deux lectures
 * de la variable pourraient diverger ; une seule fonction ne le peut pas.
 */
export function lireSujetAttendu(brut: string | undefined): Record<string, string> {
  if (brut === undefined || brut.trim() === "") throw new ConfigurationManquante("CHIFFREMENT_SUJET_ATTENDU");
  let sujetAttendu: Record<string, string>;
  try {
    sujetAttendu = JSON.parse(brut) as Record<string, string>;
  } catch (erreur) {
    throw new Error(
      `CHIFFREMENT_SUJET_ATTENDU doit être un objet JSON — par exemple ` +
        `{"C":"FR","O":"...","OU":"..."} — : ${erreur instanceof Error ? erreur.message : erreur}`,
    );
  }
  if (sujetAttendu === null || typeof sujetAttendu !== "object" || Array.isArray(sujetAttendu)
      || Object.keys(sujetAttendu).length === 0) {
    throw new Error(
      "CHIFFREMENT_SUJET_ATTENDU est vide : sans valeurs attendues, le contrôle du champ " +
        "Objet d'ETS-DT-001 § 6.2.4 ne vérifierait rien.",
    );
  }
  return sujetAttendu;
}

/**
 * Ce que l'on peut journaliser d'une configuration : tout sauf les secrets.
 *
 * Un mot de passe passé une fois dans un journal y reste. La fonction existe
 * pour qu'aucun appelant n'ait à se demander ce qu'il a le droit d'écrire.
 */
export function configLisible(config: ConfigTransport): Record<string, unknown> {
  return {
    environnement: config.environnement,
    smtp: {
      host: config.smtp.host,
      port: config.smtp.port,
      expediteur: config.smtp.expediteur,
      chiffrement: config.smtp.chiffrement,
    },
    pop3: {
      host: config.pop3.host,
      port: config.pop3.port,
      chiffrement: config.pop3.chiffrement,
      supprimerApresReleve: config.pop3.supprimerApresReleve,
    },
    chiffrementContenu: {
      mode: config.chiffrementContenu.mode,
      compresser: config.chiffrementContenu.compresser,
      sujetAttendu: config.chiffrementContenu.sujetAttendu,
    },
  };
}
