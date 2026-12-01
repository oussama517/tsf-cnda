// =============================================================================
// Accès à la base, par les fonctions déjà éprouvées.
//
// AUCUN SQL N'EST ÉCRIT ICI.
//
// La classification, le rattachement, l'idempotence et les statuts vivent en
// base et y sont testés. Les rejouer en TypeScript créerait un second endroit
// où la vérité pourrait diverger — et ce second endroit serait celui qu'on ne
// peut pas éprouver sans réseau.
//
// Cette couche ne fait donc qu'appeler des RPC.
//
// AVEC LE JETON DE L'UTILISATEUR, PAS AVEC LA CLÉ DE SERVICE
//
// Les fonctions qu'elle appelle — `b2_file_preflight`,
// `record_transmission_attempt`, `certificat_de_chiffrement`,
// `import_return_file`, `repackage_batch` — déduisent la société de la session
// par `app.current_company_id()`, et refusent (« authentication required »)
// quand il n'y en a pas. La clé `service_role` ne porte AUCUNE société : avec
// elle, le premier envoi réel échouait au contrôle avant envoi, et le
// certificat ne pouvait pas être choisi. Les suites SQL ne pouvaient pas le
// voir, elles simulent toujours une session.
//
// La couche relaie donc le jeton de l'appelant — celui que l'application
// envoie déjà, `verify_jwt` restant actif — et la clé anonyme en `apikey`. La
// RLS s'applique comme ailleurs, et la société est celle de l'utilisateur.
// =============================================================================

import type {
  CertificatSelectionne,
  EnveloppeSmtp,
  FichierB2,
  RecuTransmission,
} from "./transport.ts";

/** Lecture d'environnement, injectable : sous Node, les tests fournissent la leur. */
export type LecteurEnv = (nom: string) => string | undefined;

const envDeno: LecteurEnv = (nom) => Deno.env.get(nom);

function requis(env: LecteurEnv, nom: string): string {
  const valeur = env(nom);
  if (!valeur) throw new Error(`La variable d'environnement ${nom} n'est pas définie.`);
  return valeur;
}

/**
 * Le jeton porté par la requête HTTP, sans son préfixe « Bearer ».
 *
 * C'est lui qui donne à la base la société de l'appelant. Sans lui, rien ne
 * peut se faire : on le dit plutôt que de laisser la base répondre
 * « authentication required » à la troisième étape.
 */
export function jetonAppelant(requete: Request): string {
  const brut = requete.headers.get("Authorization") ?? "";
  const trouve = brut.match(/^Bearer\s+(\S+)$/i);
  if (!trouve) {
    throw new Error(
      "La requête ne porte aucun jeton d'utilisateur. Les fonctions de la base déduisent la " +
        "société de la session : un appel anonyme ne peut ni contrôler, ni chiffrer, ni journaliser.",
    );
  }
  return trouve[1];
}

/** Un test du catalogue de VALID-PTV-001 v1.06 (`gie_campaign_tests`). */
export interface TestCampagne {
  readonly code: string;
  readonly paragraphe: string;
  readonly intitule: string;
  readonly nature: "annuaire" | "envoi";
  readonly bal_imposee: string | null;
  readonly compression: boolean | null;
  readonly chiffrement: boolean | null;
  readonly certificat_revoque: boolean;
  readonly conditionnel: boolean;
}

/**
 * Un `bytea` tel que PostgREST le rend en JSON : `\x` puis l'hexadécimal
 * (`bytea_output = hex`, le défaut de PostgreSQL).
 */
export function depuisBytea(valeur: string): Uint8Array {
  const hexa = valeur.startsWith("\\x") ? valeur.slice(2) : valeur;
  if (hexa.length % 2 !== 0 || /[^0-9a-f]/i.test(hexa)) {
    throw new Error("Colonne binaire illisible : PostgREST devait rendre \\x suivi d'hexadécimal.");
  }
  const octets = new Uint8Array(hexa.length / 2);
  for (let i = 0; i < octets.length; i++) octets[i] = Number.parseInt(hexa.slice(2 * i, 2 * i + 2), 16);
  return octets;
}

export class BaseTsf {
  readonly #url: string;
  readonly #apikey: string;
  readonly #jeton: string;

  constructor(jeton: string, env: LecteurEnv = envDeno) {
    this.#url = requis(env, "SUPABASE_URL").replace(/\/+$/, "");
    this.#apikey = requis(env, "SUPABASE_ANON_KEY");

    // La clé de service passée comme jeton d'utilisateur : c'est exactement la
    // configuration qui échouait. On la refuse nommément.
    const cleService = env("SUPABASE_SERVICE_ROLE_KEY");
    if (cleService && jeton === cleService) {
      throw new Error(
        "La clé de service ne porte aucune société : les fonctions de la base refuseraient " +
          "l'appel. L'envoi et la relève se déclenchent avec le jeton de l'utilisateur de la " +
          "société concernée. Une relève sans utilisateur (cron) n'est pas encore raccordée.",
      );
    }
    this.#jeton = jeton;
  }

  get #entetes(): Record<string, string> {
    return {
      apikey: this.#apikey,
      Authorization: `Bearer ${this.#jeton}`,
    };
  }

  async #rpc<T>(fonction: string, params: Record<string, unknown>): Promise<T> {
    const reponse = await fetch(`${this.#url}/rest/v1/rpc/${fonction}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", ...this.#entetes },
      body: JSON.stringify(params),
    });
    if (!reponse.ok) {
      // Le corps porte le `hint` posé par les fonctions SQL : c'est lui qui
      // explique, pas le code HTTP.
      throw new Error(`${fonction} : ${reponse.status} ${await reponse.text()}`);
    }
    // Une fonction SQL « returns void » répond 204, sans corps. Le lire comme
    // du JSON échouait APRÈS l'écriture : le 16/09/2026, la confirmation de
    // Validation était consignée et /campagne/confirmer répondait 500.
    const texte = await reponse.text();
    return (texte === "" ? null : JSON.parse(texte)) as T;
  }

  /** Une lecture de table, sous la RLS de l'utilisateur. */
  async #lire<T>(chemin: string): Promise<T> {
    const reponse = await fetch(`${this.#url}/rest/v1/${chemin}`, { headers: this.#entetes });
    if (!reponse.ok) throw new Error(`Lecture ${chemin.split("?")[0]} : ${reponse.status} ${await reponse.text()}`);
    return await reponse.json() as T;
  }

  /** Le fichier figé du lot, tel qu'il partira. */
  async fichierDuLot(batchId: string): Promise<FichierB2> {
    const reponse = await fetch(
      `${this.#url}/rest/v1/transmission_files?batch_id=eq.${batchId}&select=filename,content,sha256,record_count`,
      { headers: this.#entetes },
    );
    if (!reponse.ok) throw new Error(`Lecture du fichier : ${reponse.status}`);
    const lignes = await reponse.json() as Array<
      { filename: string; content: string; sha256: string; record_count: number }
    >;
    const fichier = lignes[0];
    if (!fichier) throw new Error(`Aucun fichier B2 produit pour le lot ${batchId}.`);

    const entete = fichier.content.split("\n")[0] ?? "";
    return {
      batchId,
      filename: fichier.filename,
      content: fichier.content,
      sha256: fichier.sha256,
      // Type 000, positions 50-55 : l'identification que le plan de tests fait
      // recopier et par laquelle les retours se rattachent.
      fileId: entete.slice(49, 55).trim(),
      recordCount: fichier.record_count,
    };
  }

  /**
   * Le certificat de chiffrement, choisi EN BASE.
   *
   * `app.certificat_chiffrement_actif()` est le seul chemin, et l'écran d'état
   * l'emprunte aussi : ce qui est affiché est ce qui chiffrera. Le transport
   * n'a ni règle de sélection, ni source de repli.
   */
  async certificatPour(adresse: string): Promise<CertificatSelectionne> {
    const lignes = await this.#rpc("certificat_de_chiffrement", { p_adresse: adresse }) as Array<{
      certificate_id: string | null;
      der_base64: string | null;
      autorites_base64: string[] | null;
      crl_base64: string | null;
      fingerprint: string;
      serial: string;
      bal: string;
      revocation_source: string;
      retenu: boolean;
      motif: string;
    }>;
    const c = Array.isArray(lignes) ? lignes[0] : lignes;
    if (!c) throw new Error(`Aucune réponse du sélecteur de certificat pour « ${adresse} ».`);
    return {
      certificateId: c.certificate_id,
      derBase64: c.der_base64,
      autoritesBase64: c.autorites_base64 ?? [],
      crlBase64: c.crl_base64,
      empreinte: c.fingerprint ?? "",
      serie: c.serial ?? "",
      bal: c.bal ?? adresse,
      sourceRevocation: c.revocation_source ?? "",
      retenu: c.retenu === true,
      motif: c.motif ?? "",
    };
  }

  /**
   * L'enveloppe SMTP, composée en base.
   *
   * Un compostage neuf est tiré à chaque appel : ETS-DT-001 § 4.1.6.1 exige que
   * le champ « diffère des messages SMTP précédents ». On appelle donc une fois
   * par envoi, et l'on journalise ce qu'on a effectivement employé.
   */
  async enveloppeDuLot(batchId: string): Promise<EnveloppeSmtp> {
    const lignes = await this.#rpc("b2_smtp_envelope", { p_batch_id: batchId }) as Array<{
      subject: string;
      compostage: string;
      content_description: string;
      recipient_address: string;
      is_test: boolean;
      encryption_software_id: string;
    }>;
    const e = Array.isArray(lignes) ? lignes[0] : lignes;
    if (!e) throw new Error(`Aucune enveloppe composée pour le lot ${batchId}.`);
    return {
      subject: e.subject,
      compostage: e.compostage,
      contentDescription: e.content_description,
      recipientAddress: e.recipient_address,
      isTest: e.is_test,
      encryptionSoftwareId: e.encryption_software_id ?? "",
    };
  }

  /**
   * Le contrôle avant envoi, rejoué côté base.
   *
   * Il l'est déjà par `record_transmission_attempt`, qui refuse d'enregistrer
   * une tentative acceptée sur un fichier fautif. On le demande AVANT d'ouvrir
   * la connexion : inutile de déranger le Frontal avec un fichier qu'il
   * rejettera.
   */
  async controlerAvantEnvoi(batchId: string): Promise<Array<{ code: string; severity: string; message: string }>> {
    return await this.#rpc("b2_file_preflight", { p_batch_id: batchId });
  }

  /**
   * AVANT la remise : la base consignerait-elle cet envoi s'il était accepté ?
   * Lève le refus qu'elle opposerait — le même, mot pour mot.
   */
  async verifierConsignable(
    batchId: string,
    transport: "manuel" | "smtp_cnda" | "mock",
    sujet: string,
    chiffre: boolean,
  ): Promise<void> {
    await this.#rpc("check_transmission_recordable", {
      p_batch_id: batchId,
      p_transport: transport,
      p_smtp_subject: sujet,
      p_encrypted: chiffre,
    });
  }

  /**
   * APRÈS COUP : consigne un envoi accepté par le relais mais resté sans trace,
   * sous le sujet que citent les retours. Réservé au mode test, en base.
   */
  async reconstituerEnvoi(
    batchId: string,
    sujet: string,
    preuves: unknown[],
    identifiantDistant: string,
  ): Promise<unknown> {
    return await this.#rpc("reconcile_transmission_attempt", {
      p_batch_id: batchId,
      p_smtp_subject: sujet,
      p_evidence: preuves,
      p_remote_message_id: identifiantDistant,
    });
  }

  async journaliserTentative(
    batchId: string,
    transport: "manuel" | "smtp_cnda",
    recu: RecuTransmission,
    enveloppe?: EnveloppeSmtp,
  ): Promise<void> {
    await this.#rpc("record_transmission_attempt", {
      p_batch_id: batchId,
      p_transport: transport,
      p_status: recu.accepte ? "accepte" : "erreur",
      p_remote_message_id: recu.remoteMessageId,
      p_error_code: recu.errorCode,
      p_error_message: recu.errorMessage,
      // ETS-DT-001 § 3.3 : « lors de la première transmission d'un fichier,
      // mémoriser l'en-tête du message SMTP et le fichier joint pour permettre
      // le rapprochement ultérieur ». Le fichier l'était déjà ; l'en-tête ne
      // l'était pas, et c'est lui que citent les avis.
      p_smtp_subject: enveloppe?.subject ?? "",
      // Ce sur quoi le chiffrement a reposé, pour cet envoi. Ces valeurs ne se
      // recalculent pas après coup : le certificat peut avoir tourné, la liste
      // de révocation avoir été remplacée.
      p_certificate_fingerprint: recu.certificat?.empreinte ?? "",
      p_certificate_serial: recu.certificat?.serie ?? "",
      p_recipient_bal: recu.certificat?.bal ?? enveloppe?.recipientAddress ?? "",
      p_certificate_validation: recu.certificat?.validation ?? "",
      p_revocation_source: recu.certificat?.sourceRevocation ?? "",
      p_smtp_headers: enveloppe
        ? {
          "Subject": enveloppe.subject,
          "To": enveloppe.recipientAddress,
          "Content-Description": enveloppe.contentDescription,
          ...(enveloppe.encryptionSoftwareId
            ? { "X-SV_CHIFFREMENT": enveloppe.encryptionSoftwareId }
            : {}),
        }
        : {},
    });
  }

  // --- Le test technique CNDA ----------------------------------------------

  /** Le fichier du test technique : l'émetteur remplacé par XXXXXXXXXXXXXX. */
  async fichierTestTechnique(batchId: string): Promise<{
    filename: string;
    content: string;
    recordCount: number;
    alteredFrom: string;
  }> {
    const lignes = await this.#rpc("b2_technical_test_file", { p_batch_id: batchId }) as Array<{
      filename: string;
      content: string;
      record_count: number;
      altered_from: string;
    }>;
    const f = Array.isArray(lignes) ? lignes[0] : lignes;
    if (!f) throw new Error(`Aucun fichier de test technique pour le lot ${batchId}.`);
    return { filename: f.filename, content: f.content, recordCount: f.record_count, alteredFrom: f.altered_from };
  }

  /** AVANT la remise : la base consignerait-elle ce test ? Lève son refus, mot pour mot. */
  async verifierTestTechnique(batchId: string, sujet: string): Promise<void> {
    await this.#rpc("check_technical_test_sendable", { p_batch_id: batchId, p_smtp_subject: sujet });
  }

  /** Consigne l'envoi du fichier altéré, sous le sujet du message. */
  async journaliserTestTechnique(batchId: string, recu: RecuTransmission, enveloppe: EnveloppeSmtp): Promise<void> {
    await this.#rpc("record_technical_test_attempt", {
      p_batch_id: batchId,
      p_status: recu.accepte ? "accepte" : "erreur",
      p_remote_message_id: recu.remoteMessageId,
      p_error_code: recu.errorCode,
      p_error_message: recu.errorMessage,
      p_smtp_subject: enveloppe.subject,
      p_smtp_headers: {
        "Subject": enveloppe.subject,
        "To": enveloppe.recipientAddress,
        "Content-Description": enveloppe.contentDescription,
      },
    });
  }

  /**
   * Appel générique, pour les fonctions dont le contrat vit entièrement en base
   * — les simulateurs, notamment. Public à dessein : le transport simulé doit
   * pouvoir les atteindre sans que cette classe connaisse ses scénarios.
   */
  appelerRpc(nom: string, params: Record<string, unknown>): Promise<unknown> {
    return this.#rpc(nom, params);
  }

  /**
   * Analyse un retour selon sa famille.
   *
   * L'aiguillage vit en base, dans `parse_return_file()`. Le refaire ici
   * créerait un second endroit où décider, et c'est celui qu'on ne teste pas
   * qui finirait par mentir.
   */
  async analyserRetour(returnFileId: string): Promise<{ parsed: boolean; parse_error_code: string }> {
    return await this.#rpc("parse_return_file", { p_return_file_id: returnFileId });
  }

  /** Faut-il réessayer cet envoi, et à partir de quand. */
  async conseilDeReprise(batchId: string): Promise<
    Array<{ should_retry: boolean; reason: string; attempts: number; retry_after: string | null }>
  > {
    return await this.#rpc("transmission_retry_advice", { p_batch_id: batchId });
  }

  /** Reprend un lot rejeté dans un lot neuf, au rang de lot différent. */
  async reprendreLot(batchId: string, motif: string): Promise<{ id: string; number: string }> {
    return await this.#rpc("repackage_batch", {
      p_batch_id: batchId,
      p_reason: motif,
    });
  }

  // --- La campagne GIE VALID-PTV-001 v1.06 ----------------------------------

  /** Les contrôles d'un test de la campagne, tels que la base les juge. */
  async controlesCampagne(
    test: string,
    batchId: string | null = null,
  ): Promise<Array<{ controle: string; categorie: string; ok: boolean; detail: string }>> {
    return await this.#rpc("gie_campaign_checks", { p_test_code: test, p_batch_id: batchId });
  }

  /** Le test du catalogue : BAL imposée, compression, chiffrement… */
  async testCampagne(test: string): Promise<TestCampagne> {
    const lignes = await this.#lire<TestCampagne[]>(
      `gie_campaign_tests?code=eq.${encodeURIComponent(test)}` +
        "&select=code,paragraphe,intitule,nature,bal_imposee,compression,chiffrement,certificat_revoque,conditionnel",
    );
    if (!lignes[0]) throw new Error(`Test « ${test} » inconnu de la campagne VALID-PTV-001 v1.06.`);
    return lignes[0];
  }

  /** Le point d'accès de l'annuaire, cité des documents (gie_directory_endpoints). */
  async pointAnnuaire(
    environnement: string,
    usage: "certificat" | "revocation",
  ): Promise<{ id: string; host: string; dn_template: string; attribute: string; source: string }> {
    const lignes = await this.#lire<Array<{ id: string; host: string; dn_template: string; attribute: string; source: string }>>(
      `gie_directory_endpoints?environment=eq.${environnement}&purpose=eq.${usage}&select=id,host,dn_template,attribute,source`,
    );
    if (!lignes[0]) throw new Error(`Aucun point d'accès ${usage} en ${environnement} dans gie_directory_endpoints.`);
    return lignes[0];
  }

  /** La BAL est-elle une BAL AMO du frontal de Validation (VALID-PTV-001 § 3.1) ? */
  async estBalFrontalVl(bal: string): Promise<boolean> {
    const lignes = await this.#lire<Array<{ bal: string }>>(
      `gie_vl_mailboxes?bal=eq.${encodeURIComponent(bal)}&famille=eq.AMO&select=bal`,
    );
    return lignes.length === 1;
  }

  /** Les certificats d'autorité installés (§ 5.3), en DER. */
  async autoritesInstallees(environnement: string): Promise<Uint8Array[]> {
    const lignes = await this.#lire<Array<{ der: string | null }>>(
      `gie_certificates?environment=eq.${environnement}&role=eq.autorite&select=der&order=fetched_at.asc`,
    );
    return lignes.filter((l) => l.der).map((l) => depuisBytea(l.der!));
  }

  /** La liste de révocation la plus récente, en DER, ou null. */
  async listeRevocationInstallee(environnement: string): Promise<Uint8Array | null> {
    const lignes = await this.#lire<Array<{ der: string | null }>>(
      `gie_revocation_lists?environment=eq.${environnement}&select=der` +
        "&order=this_update.desc.nullslast,fetched_at.desc&limit=1",
    );
    return lignes[0]?.der ? depuisBytea(lignes[0].der) : null;
  }

  /** Les certificats de destinataire installés : BAL, série, empreinte. */
  async certificatsDestinataires(environnement: string): Promise<Array<{ bal: string; serial: string; fingerprint: string }>> {
    return await this.#lire(
      `gie_certificates?environment=eq.${environnement}&role=eq.destinataire&select=bal,serial,fingerprint&order=fetched_at.asc`,
    );
  }

  /** `import_gie_certificate()`, la source unique du certificat de chiffrement. */
  async importerCertificatGie(p: {
    role: "destinataire" | "autorite";
    environnement: string;
    bal: string;
    sujet: string;
    serie: string;
    empreinte: string;
    debut: Date;
    fin: Date;
    derBase64: string;
  }): Promise<unknown> {
    return await this.#rpc("import_gie_certificate", {
      p_role: p.role,
      p_environment: p.environnement,
      p_bal: p.bal,
      p_subject_dn: p.sujet,
      p_serial: p.serie,
      p_fingerprint: p.empreinte,
      p_not_before: p.debut.toISOString(),
      p_not_after: p.fin.toISOString(),
      p_der_base64: p.derBase64,
    });
  }

  async importerListeRevocation(p: {
    environnement: string;
    emetteur: string;
    emiseLe: Date;
    prochaineLe: Date | null;
    series: string[];
    derBase64: string;
  }): Promise<unknown> {
    return await this.#rpc("import_gie_revocation_list", {
      p_environment: p.environnement,
      p_issuer_dn: p.emetteur,
      p_this_update: p.emiseLe.toISOString(),
      p_next_update: p.prochaineLe ? p.prochaineLe.toISOString() : null,
      p_serials: p.series,
      p_der_base64: p.derBase64,
    });
  }

  /**
   * Le certificat révoqué que les tests 6.9.1.2 et 6.9.1.4 imposent, sous la
   * forme du sélecteur, avec sa dérogation. La base refuse hors de ces deux
   * tests, hors 02997, hors société de campagne : `retenu` est alors faux.
   */
  async certificatImpose(test: string, bal: string): Promise<CertificatSelectionne> {
    const lignes = await this.#rpc("gie_campaign_certificat_impose", { p_test_code: test, p_bal: bal }) as Array<{
      certificate_id: string | null;
      der_base64: string | null;
      autorites_base64: string[] | null;
      crl_base64: string | null;
      fingerprint: string;
      serial: string;
      bal: string;
      revocation_source: string;
      retenu: boolean;
      motif: string;
      derogation: string | null;
    }>;
    const c = Array.isArray(lignes) ? lignes[0] : lignes;
    if (!c) throw new Error(`Aucune réponse pour le certificat imposé du test ${test}.`);
    return {
      certificateId: c.certificate_id,
      derBase64: c.der_base64,
      autoritesBase64: c.autorites_base64 ?? [],
      crlBase64: c.crl_base64,
      empreinte: c.fingerprint ?? "",
      serie: c.serial ?? "",
      bal: c.bal ?? bal,
      sourceRevocation: c.revocation_source ?? "",
      retenu: c.retenu === true,
      motif: c.motif ?? "",
      derogationRevocation: c.derogation ?? undefined,
    };
  }

  /** Un 4000 est-il rattaché à une exécution de ce test ? */
  async quatreMilleRecu(test: string): Promise<boolean> {
    const lignes = await this.#lire<unknown[]>(
      `gie_campaign_trace?test=eq.${encodeURIComponent(test)}&message_service_code=eq.4000&select=run_id&limit=1`,
    );
    return lignes.length > 0;
  }

  async consignerEnvoiCampagne(p: {
    test: string;
    batchId: string;
    jeton: string;
    bal: string;
    identifiantFichier: string;
    fichier: string;
    compression: boolean;
    chiffrement: boolean;
    descriptionContenu: string;
    identifiantLogiciel: string;
    empreinte: string;
    serie: string;
    derogation: string;
    smtpAccepte: boolean;
    smtpCode: string;
    smtpMessage: string;
    remoteMessageId: string;
  }): Promise<string> {
    return await this.#rpc("gie_campaign_record_send_run", {
      p_test_code: p.test,
      p_batch_id: p.batchId,
      p_apercu_jeton: p.jeton,
      p_bal: p.bal,
      p_file_id: p.identifiantFichier,
      p_filename: p.fichier,
      p_compression: p.compression,
      p_chiffrement: p.chiffrement,
      p_content_description: p.descriptionContenu,
      p_encryption_software_id: p.identifiantLogiciel,
      p_certificate_fingerprint: p.empreinte,
      p_certificate_serial: p.serie,
      p_derogation: p.derogation,
      p_smtp_accepte: p.smtpAccepte,
      p_smtp_code: p.smtpCode,
      p_smtp_message: p.smtpMessage,
      p_remote_message_id: p.remoteMessageId,
    });
  }

  /** Une ligne de la trace de campagne. */
  async traceExecution(runId: string): Promise<Record<string, unknown> | null> {
    const lignes = await this.#lire<Array<Record<string, unknown>>>(`gie_campaign_trace?run_id=eq.${runId}`);
    return lignes[0] ?? null;
  }

  /** Toute la trace, dans l'ordre des exécutions. */
  async traceCampagne(): Promise<Array<Record<string, unknown>>> {
    return await this.#lire("gie_campaign_trace?order=date_heure.asc");
  }

  /** Test par test : prêt localement, paramètres manquants, exécutable. */
  async etatCampagne(): Promise<Array<Record<string, unknown>>> {
    return await this.#rpc("gie_campaign_readiness_by_test", {});
  }

  /** La confirmation de l'interlocuteur Validation — pour les Autres PS, elle tient lieu d'ARL. */
  async confirmerExecution(runId: string, commentaire: string): Promise<void> {
    await this.#rpc("gie_campaign_confirm", { p_run_id: runId, p_commentaire: commentaire });
  }

  /** Un certificat révoqué FOURNI PAR LE GIE pour 6.9.1.2 ou 6.9.1.4. */
  async importerCertificatRevoque(p: {
    test: string;
    derBase64: string;
    empreinte: string;
    serie: string;
    sujet: string;
    debut: Date;
    fin: Date;
    source: string;
  }): Promise<unknown> {
    return await this.#rpc("import_gie_campaign_revoked_certificate", {
      p_test_code: p.test,
      p_der_base64: p.derBase64,
      p_fingerprint: p.empreinte,
      p_serial: p.serie,
      p_subject_dn: p.sujet,
      p_not_before: p.debut.toISOString(),
      p_not_after: p.fin.toISOString(),
      p_source: p.source,
    });
  }

  /** Une exécution d'annuaire (§ 5.5, § 5.6) dans la trace de campagne. */
  async consignerExecutionAnnuaire(p: {
    test: string;
    dn: string;
    attribut: string;
    empreinte: string;
    conforme: boolean;
    verification: string;
  }): Promise<string> {
    return await this.#rpc("gie_campaign_record_directory_run", {
      p_test_code: p.test,
      p_dn: p.dn,
      p_attribut: p.attribut,
      p_empreinte: p.empreinte,
      p_conforme: p.conforme,
      p_verification: p.verification,
    });
  }

  /**
   * Enregistre un retour relevé. Idempotent par empreinte côté base : relever
   * deux fois la même boîte ne crée pas deux lignes, et rien ici n'a besoin de
   * s'en souvenir.
   */
  async enregistrerRetour(
    filename: string,
    rawContent: string,
    entetes: Readonly<Record<string, string>> = {},
  ): Promise<{ id: string; kind: string; reference: string }> {
    return await this.#rpc("import_return_file", {
      p_filename: filename,
      p_content: rawContent,
      // Nature laissée au classeur de la base : une relève automatique n'en
      // sait pas plus que lui.
      p_kind: null,
      p_reference: "",
      // RG_PR601 : le sujet du message aller, par lequel le retour se
      // rattache à son lot.
      p_in_reply_to: entetes["In-Reply-To"] ?? "",
      // RG_PR600 et 602 : « SERVICE » dans la description, code rejet dans le
      // sujet. C'est par eux qu'un 4000 est reconnu.
      p_headers: entetes,
    });
  }
}
