// =============================================================================
// Les envois de la campagne GIE VALID-PTV-001 v1.06 — tests 6.5 et 6.9.
//
// LA RÈGLE
//
// Aucun envoi réel ne part sans qu'on ait d'abord montré que tous les
// prérequis du test sont réunis. Elle est tenue par construction :
//
//   1. `preparerEnvoiCampagne()` — l'APERÇU — n'envoie rien. Il rejoue les
//      contrôles de la base, ceux de la configuration, chiffre À BLANC avec le
//      certificat qui servira (les six contrôles d'ETS-DT-001 § 6.2.4 passent
//      donc réellement), monte le message et en montre les en-têtes. Quand tout
//      est vert, il rend un JETON : l'empreinte de ce qui partira.
//
//   2. `envoyerCampagne()` refait l'aperçu, et n'envoie que si le jeton fourni
//      est identique. Un certificat qui a tourné, un fichier régénéré, une BAL
//      qui a changé : le jeton change, l'envoi est refusé.
//
// Chaque envoi laisse sa ligne dans `gie_campaign_runs` : c'est la trace que
// la campagne exige — date, test, BAL, identifiant du fichier, compression,
// chiffrement, certificat, résultat SMTP, message de service, statut final.
//
// CE QUI VARIE D'UN TEST À L'AUTRE
//
// La compression (6.9.1.1 contre 6.9.1.3) et, pour 6.9.1.2 et 6.9.1.4, le
// certificat : révoqué et imposé par le GIE au premier envoi, valide au renvoi
// qui suit le 4000. Tout le reste — enveloppe, fichier, journal — est celui du
// transport ordinaire, qui n'en sait rien : la compression passe par une COPIE
// de la configuration, le certificat par le résolveur injecté.
//
// Les tests 6.9.2.1 et 6.9.2.2 partent en clair : la même copie porte alors le
// mode « aucun », que le transport n'honore que sous GIE_VALIDATION. La
// configuration du transport, elle, reste « cms » pour tout autre envoi.
// =============================================================================

import type { ConfigTransport } from "./config.ts";
import { ChiffrementRefuse, type FluxEnClair, preparerFluxEnClair } from "./chiffrement.ts";
import { DirectCndaSmtpTransport, monterMessage } from "./smtp.ts";
import type { CertificatSelectionne, EnveloppeSmtp, FichierB2, RecuTransmission } from "./transport.ts";
import { octetsTransmis } from "./transport.ts";
import type { TestCampagne } from "./db.ts";

export type Phase = "revoque" | "renvoi";

export interface Controle {
  readonly controle: string;
  readonly categorie: string;
  readonly ok: boolean;
  readonly detail: string;
}

/** Ce que la campagne demande à la base. `BaseTsf` l'implémente ; les tests, un double. */
export interface BaseCampagne {
  testCampagne(test: string): Promise<TestCampagne>;
  controlesCampagne(test: string, batchId: string | null): Promise<Controle[]>;
  fichierDuLot(batchId: string): Promise<FichierB2>;
  enveloppeDuLot(batchId: string): Promise<EnveloppeSmtp>;
  certificatPour(adresse: string): Promise<CertificatSelectionne>;
  certificatImpose(test: string, bal: string): Promise<CertificatSelectionne>;
  quatreMilleRecu(test: string): Promise<boolean>;
  journaliserTentative(
    batchId: string,
    transport: "manuel" | "smtp_cnda",
    recu: RecuTransmission,
    enveloppe?: EnveloppeSmtp,
  ): Promise<void>;
  consignerEnvoiCampagne(p: EnvoiConsigne): Promise<string>;
  traceExecution(runId: string): Promise<Record<string, unknown> | null>;
}

export interface EnvoiConsigne {
  readonly test: string;
  readonly batchId: string;
  readonly jeton: string;
  readonly bal: string;
  readonly identifiantFichier: string;
  readonly fichier: string;
  readonly compression: boolean;
  readonly chiffrement: boolean;
  readonly descriptionContenu: string;
  readonly identifiantLogiciel: string;
  readonly empreinte: string;
  readonly serie: string;
  readonly derogation: string;
  readonly smtpAccepte: boolean;
  readonly smtpCode: string;
  readonly smtpMessage: string;
  readonly remoteMessageId: string;
}

export interface DemandeCampagne {
  readonly batchId: string;
  readonly test: string;
  /** Pour 6.9.1.2 et 6.9.1.4 seulement : premier envoi (certificat révoqué) ou renvoi après le 4000. */
  readonly phase?: Phase | null;
}

export interface OptionsCampagne {
  /** La configuration chargée, ou l'erreur qui en empêche le chargement — elle devient un prérequis manquant. */
  readonly config: ConfigTransport | Error;
  /** `TELETRANSMISSION_TRANSPORT` : la campagne passe par `smtp_cnda`, et par lui seul. */
  readonly transport: string;
  readonly entetesSupplementaires?: Record<string, string>;
  /** Injecté par les tests : construit le transport à partir de la copie de configuration. */
  readonly fabriquerTransport?: (config: ConfigTransport, resolveur: (a: string) => Promise<CertificatSelectionne>) => TransportCampagne;
}

/** Le strict nécessaire du transport SMTP : chiffrer à blanc, puis envoyer. */
export interface TransportCampagne {
  chiffrerPourEnvoi(fichier: FichierB2, enveloppe: EnveloppeSmtp): Promise<
    { flux: { base64: string; suffixeDescription: string; trace: { derogationRevocation: string } }; selection: CertificatSelectionne } | null
  >;
  sendB2(fichier: FichierB2, enveloppe: EnveloppeSmtp): Promise<RecuTransmission>;
}

export interface ApercuEnvoi {
  readonly test: string;
  readonly paragraphe: string;
  readonly intitule: string;
  readonly phase: Phase | null;
  readonly pret: boolean;
  readonly controles: Controle[];
  readonly envoi: {
    readonly bal: string;
    readonly fichier: string;
    readonly identifiantFichier: string;
    readonly compression: boolean;
    readonly chiffrement: boolean;
    readonly descriptionContenu: string;
    readonly identifiantLogicielChiffrement: string;
    readonly certificat: { readonly empreinte: string; readonly serie: string; readonly derogation: string } | null;
    /** Les en-têtes du message tel qu'il partirait — sujet et compostage exceptés, tirés neufs à l'envoi. */
    readonly entetes: string[];
  } | null;
  /** Présent seulement quand tout est prêt. À redonner, tel quel, à l'envoi. */
  readonly jeton: string | null;
}

/** Une demande mal formée : ni aperçu, ni envoi. */
export class DemandeInvalide extends Error {
  constructor(message: string) {
    super(message);
    this.name = "DemandeInvalide";
  }
}

interface Preparation {
  readonly apercu: ApercuEnvoi;
  readonly transport: TransportCampagne | null;
  readonly fichier: FichierB2 | null;
  readonly enveloppe: EnveloppeSmtp | null;
  readonly configTest: ConfigTransport | null;
}

// --- L'aperçu ----------------------------------------------------------------

export async function preparerEnvoiCampagne(
  base: BaseCampagne,
  demande: DemandeCampagne,
  options: OptionsCampagne,
): Promise<ApercuEnvoi> {
  return (await preparer(base, demande, options)).apercu;
}

async function preparer(base: BaseCampagne, demande: DemandeCampagne, options: OptionsCampagne): Promise<Preparation> {
  const t = await base.testCampagne(demande.test);
  if (t.nature !== "envoi") {
    throw new DemandeInvalide(`Le test ${t.code} (${t.paragraphe}) est un test d'annuaire : il s'exécute par /campagne/annuaire.`);
  }
  const phase = demande.phase ?? null;
  if (t.certificat_revoque && phase !== "revoque" && phase !== "renvoi") {
    throw new DemandeInvalide(
      `Le test ${t.paragraphe} se joue en deux envois : préciser « phase » — « revoque » pour le premier, ` +
        "chiffré avec le certificat révoqué fourni par le GIE, « renvoi » pour la même facture après le 4000.",
    );
  }
  if (!t.certificat_revoque && phase !== null) {
    throw new DemandeInvalide(`Le test ${t.paragraphe} n'a pas de phase : il n'impose aucun certificat révoqué.`);
  }

  // === Les contrôles de la base =============================================
  const controles: Controle[] = (await base.controlesCampagne(t.code, demande.batchId))
    // Le premier envoi a besoin du certificat imposé, le renvoi du certificat
    // valide : chaque phase n'exige que le sien.
    .filter((c) => !(phase === "revoque" && c.controle === "certificat_de_renvoi"))
    .filter((c) => !(phase === "renvoi" && c.controle === "certificat_revoque_impose"));

  if (phase === "renvoi") {
    const recu = await base.quatreMilleRecu(t.code);
    controles.push({
      controle: "quatre_mille_recu",
      categorie: "externe",
      ok: recu,
      detail: recu
        ? `Le 4000 du premier envoi est reçu : la même facture repart, chiffrée avec le certificat valide (${t.paragraphe}).`
        : `Aucun message de service 4000 n'est rattaché à ce test : le renvoi n'a pas encore lieu d'être (${t.paragraphe}).`,
    });
  }

  // === La configuration du transport ========================================
  const config = options.config;
  controles.push({
    controle: "transport_smtp_cnda",
    categorie: "externe",
    ok: options.transport === "smtp_cnda",
    detail: options.transport === "smtp_cnda"
      ? "TELETRANSMISSION_TRANSPORT=smtp_cnda."
      : `TELETRANSMISSION_TRANSPORT vaut « ${options.transport} » : la campagne n'emprunte que smtp_cnda.`,
  });
  if (config instanceof Error) {
    controles.push({ controle: "configuration_transport", categorie: "externe", ok: false, detail: config.message });
    return sansEnvoi(t, phase, controles);
  }
  controles.push({
    controle: "environnement_gie_validation",
    categorie: "externe",
    ok: config.environnement === "GIE_VALIDATION",
    detail: config.environnement === "GIE_VALIDATION"
      ? "TELETRANSMISSION_ENV=GIE_VALIDATION : frontal de test du service Validation."
      : `TELETRANSMISSION_ENV vaut « ${config.environnement} » : un envoi de campagne exige GIE_VALIDATION.`,
  });
  // Le transport chiffre : c'est sa configuration pour tout envoi. Un test
  // non chiffré ne la change pas, il part en clair par sa propre copie.
  controles.push({
    controle: "mode_chiffrement",
    categorie: "externe",
    ok: config.chiffrementContenu.mode === "cms",
    detail: t.chiffrement
      ? `CHIFFREMENT_CONTENU vaut « ${config.chiffrementContenu.mode} », le test ${t.paragraphe} demande « cms ».`
      : `Le test ${t.paragraphe} part en clair par définition ; CHIFFREMENT_CONTENU vaut « ${config.chiffrementContenu.mode} » ` +
        "et doit rester « cms » pour tout autre envoi.",
  });

  // === Le fichier et son enveloppe ==========================================
  const fichier = await base.fichierDuLot(demande.batchId);
  const enveloppe = await base.enveloppeDuLot(demande.batchId);
  controles.push({
    controle: "bal_enveloppe",
    categorie: "local",
    ok: t.bal_imposee === null || enveloppe.recipientAddress === t.bal_imposee,
    detail: t.bal_imposee === null || enveloppe.recipientAddress === t.bal_imposee
      ? `Le message part vers ${enveloppe.recipientAddress}.`
      : `Le test ${t.paragraphe} impose ${t.bal_imposee} ; l'enveloppe désigne ${enveloppe.recipientAddress}.`,
  });
  controles.push({
    controle: "profil_test",
    categorie: "local",
    ok: enveloppe.isTest && enveloppe.contentDescription.startsWith("IRISTEST/"),
    detail: `Description de contenu « ${enveloppe.contentDescription} » (ETS-DT-001 § 6.3.2 : IRISTEST pour un flux de test).`,
  });

  // === Le chiffrement, à blanc, avec le certificat qui servira ==============
  const compression = t.compression === true;
  const configTest: ConfigTransport = {
    ...config,
    chiffrementContenu: {
      ...config.chiffrementContenu,
      mode: t.chiffrement ? config.chiffrementContenu.mode : "aucun",
      compresser: compression,
    },
  };
  const resolveur = phase === "revoque"
    ? (adresse: string) => base.certificatImpose(t.code, adresse)
    : (adresse: string) => base.certificatPour(adresse);
  const transport = options.fabriquerTransport
    ? options.fabriquerTransport(configTest, resolveur)
    : new DirectCndaSmtpTransport(configTest, resolveur);

  let chiffre: Awaited<ReturnType<TransportCampagne["chiffrerPourEnvoi"]>> = null;
  if (t.chiffrement && config.chiffrementContenu.mode === "cms") {
    try {
      chiffre = await transport.chiffrerPourEnvoi(fichier, enveloppe);
      const derogation = chiffre?.flux.trace.derogationRevocation ?? "";
      controles.push({
        controle: "chiffrement_a_blanc",
        categorie: "externe",
        ok: true,
        detail: `Six contrôles d'ETS-DT-001 § 6.2.4 satisfaits${derogation ? ` hors révocation (${derogation})` : ""} ; ` +
          `certificat ${chiffre?.selection.serie} (${chiffre?.selection.empreinte}).`,
      });
      if (phase === "revoque") {
        controles.push({
          controle: "revocation_constatee",
          categorie: "externe",
          ok: derogation !== "",
          detail: derogation === ""
            ? "Le certificat imposé est encore valide et la liste de révocation installée ne le nomme pas : " +
              "retélécharger la liste (§ 5.6) avant ce test."
            : /périmé le/.test(derogation)
            ? `Le certificat imposé est hors d'usage : ${derogation}. Le 4000 est attendu.`
            : "La liste de révocation installée nomme bien le certificat imposé : le 4000 est attendu.",
        });
      }
    } catch (erreur) {
      controles.push({
        controle: "chiffrement_a_blanc",
        categorie: "externe",
        ok: false,
        detail: erreur instanceof ChiffrementRefuse
          ? [erreur.message, ...erreur.echecs.map((e) => e.message)].join(" ")
          : erreur instanceof Error ? erreur.message : String(erreur),
      });
    }
  }

  // === Le flux en clair, préparé comme il partira ===========================
  let enClair: FluxEnClair | null = null;
  if (!t.chiffrement) {
    try {
      enClair = await preparerFluxEnClair(octetsTransmis(fichier), compression);
      controles.push({
        controle: "flux_en_clair",
        categorie: "local",
        ok: config.environnement === "GIE_VALIDATION",
        detail:
          `Aucun certificat : message single part portant l'entité MIME de l'annexe A3-1 d'ETS-DT-001 ` +
          `(Application/EDI-consent, BASE64${compression ? ", fichier compressé GZIP" : ""}). ` +
          "Le 4020 « Flux non chiffré » ne s'applique pas aux flux IR (ETS-DT-001, annexe 1).",
      });
    } catch (erreur) {
      controles.push({
        controle: "flux_en_clair",
        categorie: "local",
        ok: false,
        detail: erreur instanceof Error ? erreur.message : String(erreur),
      });
    }
  }

  const description = enveloppe.contentDescription
    + (chiffre?.flux.suffixeDescription ?? enClair?.suffixeDescription ?? "");
  const message = monterMessage(
    config.smtp.expediteur,
    fichier,
    enveloppe,
    chiffre ? (chiffre.flux as Parameters<typeof monterMessage>[3]) : enClair,
    options.entetesSupplementaires ?? {},
  );
  const entetes = message.split("\r\n\r\n")[0].split("\r\n")
    // Sujet, date et identifiant se tirent neufs à l'envoi (§ 4.1.6.1 : le
    // compostage « diffère des messages SMTP précédents ») : les montrer ici
    // laisserait croire qu'ils partiront tels quels.
    .filter((l) => !/^(Subject|Date|Message-ID):/i.test(l));

  const pret = controles.every((c) => c.ok);
  const selection = chiffre?.selection ?? null;
  const certificat = selection
    ? { empreinte: selection.empreinte, serie: selection.serie, derogation: chiffre?.flux.trace.derogationRevocation ?? "" }
    : null;

  const envoi = {
    bal: enveloppe.recipientAddress,
    fichier: fichier.filename,
    identifiantFichier: fichier.fileId,
    compression,
    chiffrement: t.chiffrement === true,
    descriptionContenu: description,
    identifiantLogicielChiffrement: enveloppe.encryptionSoftwareId,
    certificat,
    entetes,
  };

  const jeton = pret
    ? await empreinteJson({
      test: t.code,
      phase,
      batchId: demande.batchId,
      fichier: fichier.sha256,
      identifiantFichier: fichier.fileId,
      bal: enveloppe.recipientAddress,
      description,
      compression,
      chiffrement: envoi.chiffrement,
      logiciel: enveloppe.encryptionSoftwareId,
      certificat: certificat?.empreinte ?? "",
      derogation: certificat?.derogation ?? "",
      expediteur: config.smtp.expediteur,
      serveur: `${config.smtp.host}:${config.smtp.port}`,
      environnement: config.environnement,
    })
    : null;

  return {
    apercu: { test: t.code, paragraphe: t.paragraphe, intitule: t.intitule, phase, pret, controles, envoi, jeton },
    transport,
    fichier,
    enveloppe,
    configTest,
  };
}

function sansEnvoi(t: TestCampagne, phase: Phase | null, controles: Controle[]): Preparation {
  return {
    apercu: { test: t.code, paragraphe: t.paragraphe, intitule: t.intitule, phase, pret: false, controles, envoi: null, jeton: null },
    transport: null,
    fichier: null,
    enveloppe: null,
    configTest: null,
  };
}

// --- L'envoi -----------------------------------------------------------------

export interface ResultatEnvoiCampagne {
  readonly envoye: boolean;
  /** `prerequis` : un contrôle a rougi ; `jeton` : l'état n'est plus celui de l'aperçu ; `smtp` : le relais a refusé. */
  readonly refus: "prerequis" | "jeton" | "smtp" | null;
  readonly message: string;
  readonly apercu: ApercuEnvoi;
  readonly executionId: string | null;
  readonly trace: Record<string, unknown> | null;
  readonly journal: string;
}

export async function envoyerCampagne(
  base: BaseCampagne,
  demande: DemandeCampagne & { readonly jeton: string },
  options: OptionsCampagne,
): Promise<ResultatEnvoiCampagne> {
  const p = await preparer(base, demande, options);
  const { apercu } = p;

  if (!apercu.pret || !p.transport || !p.fichier || !p.enveloppe || !p.configTest) {
    return {
      envoye: false,
      refus: "prerequis",
      message: `Rien n'est parti : ${apercu.controles.filter((c) => !c.ok).length} prérequis manquant(s).`,
      apercu,
      executionId: null,
      trace: null,
      journal: "",
    };
  }
  if (!demande.jeton || demande.jeton !== apercu.jeton) {
    return {
      envoye: false,
      refus: "jeton",
      message:
        "Rien n'est parti : le jeton ne correspond pas à l'état actuel. Refaire l'aperçu " +
        "(/campagne/apercu), le relire, puis renvoyer le jeton qu'il rend.",
      apercu,
      executionId: null,
      trace: null,
      journal: "",
    };
  }

  const recu = await p.transport.sendB2(p.fichier, p.enveloppe);

  // Le journal ordinaire d'abord : c'est lui qui porte la tentative, et le
  // rattachement des retours par In-Reply-To en dépend. S'il refuse, l'envoi
  // n'en est pas moins parti : on le dit, et la trace de campagne s'écrit quand
  // même.
  let journal = "consigné";
  try {
    await base.journaliserTentative(demande.batchId, "smtp_cnda", recu, p.enveloppe);
  } catch (erreur) {
    journal = `NON consigné : ${erreur instanceof Error ? erreur.message : String(erreur)}`;
  }

  const validation = recu.certificat?.validation ?? "";
  const derogation = validation.startsWith("conforme hors révocation — ")
    ? validation.slice("conforme hors révocation — ".length)
    : "";
  const executionId = await base.consignerEnvoiCampagne({
    test: apercu.test,
    batchId: demande.batchId,
    jeton: demande.jeton,
    bal: p.enveloppe.recipientAddress,
    identifiantFichier: p.fichier.fileId,
    fichier: p.fichier.filename,
    // Compressé en clair aussi, pour le test 6.9.2.2.
    compression: p.configTest.chiffrementContenu.compresser,
    chiffrement: p.configTest.chiffrementContenu.mode === "cms",
    descriptionContenu: apercu.envoi?.descriptionContenu ?? p.enveloppe.contentDescription,
    identifiantLogiciel: p.enveloppe.encryptionSoftwareId,
    empreinte: recu.certificat?.empreinte ?? "",
    serie: recu.certificat?.serie ?? "",
    derogation,
    smtpAccepte: recu.accepte,
    smtpCode: recu.errorCode,
    smtpMessage: recu.errorMessage,
    remoteMessageId: recu.remoteMessageId,
  });

  return {
    envoye: recu.accepte,
    refus: recu.accepte ? null : "smtp",
    message: recu.accepte
      ? "Remis au relais SMTP. L'acceptation par le frontal se constate par l'interlocuteur Validation (pas d'ARL pour les Autres PS, § 6.2)."
      : `Refusé : ${recu.errorCode} ${recu.errorMessage}`,
    apercu,
    executionId,
    trace: await base.traceExecution(executionId),
    journal,
  };
}

async function empreinteJson(valeur: unknown): Promise<string> {
  const octets = new TextEncoder().encode(JSON.stringify(valeur));
  const condensat = new Uint8Array(await crypto.subtle.digest("SHA-256", octets));
  return [...condensat].map((o) => o.toString(16).padStart(2, "0")).join("");
}
