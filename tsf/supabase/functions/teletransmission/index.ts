// =============================================================================
// TeletransmissionService — point d'entrée HTTP.
//
// Deux opérations, et rien d'autre :
//
//   POST /send { batchId }  remet le fichier B2 au transport configuré
//   POST /poll              relève la boîte de retour et enregistre le brut
//                           { depuis?, apercu? } : borne dans le temps, aperçu
//                           sans import
//   POST /reconcilier       { batchId, depuis } : consigne un envoi accepté
//                           mais resté sans trace, sous le sujet que citent
//                           les retours (mode test seulement)
//   POST /test-technique    { batchId } : remet le fichier du test technique
//                           CNDA — émetteur XXXXXXXXXXXXXX — et le consigne
//                           (recette CNDA seulement)
//
// Et, à part, les routes de la campagne GIE VALID-PTV-001 v1.06 — voir
// `routerCampagne()` : aucune n'envoie sans aperçu préalable.
//
// La spécification prévoit que la relève soit automatisée par un worker et que
// la route reste réservée à l'administration. Ici, la route EST le worker :
// c'est le planificateur — cron Supabase ou appel externe — qui la déclenche.
// Ajouter une boucle interne ferait deux mécanismes de reprise pour un seul
// besoin.
//
// SÉCURITÉ. La fonction porte les mots de passe de la boîte : elle ne doit
// jamais être exposée sans jeton. `verify_jwt` reste actif (défaut Supabase), et
// c'est ce même jeton — celui de l'utilisateur — qui est relayé à la base : la
// société, la RLS et les droits sont les siens. Aucun secret n'est journalisé
// — voir `configLisible()`.
// =============================================================================

import { chargerConfig, type ConfigTransport, configLisible, lireSujetAttendu } from "./config.ts";
import { DirectCndaSmtpTransport, ExportManuelTransport, MockCndaTransport } from "./smtp.ts";
import type { TransportProvider } from "./transport.ts";
import { BaseTsf, jetonAppelant } from "./db.ts";
import { RegistreParseurs } from "./returns.ts";
import { envoyerLot } from "./envoi.ts";
import { envoyerTestTechnique } from "./testTechnique.ts";
import { apercuMessage, preuvesDuLot, retenirDepuis } from "./releve.ts";
import {
  acquerirCertificat,
  apercuAnnuaire,
  deposerCertificatRevoque,
  derDepuisTexte,
  ErreurLdap,
  installerAutorite,
  PrerequisManquants,
  telechargerListeRevocation,
  type TestAnnuaire,
} from "./annuaire.ts";
import { DemandeInvalide, envoyerCampagne, type OptionsCampagne, type Phase, preparerEnvoiCampagne } from "./campagne.ts";
import { sonderPop3, sonderSmtp } from "./sonde.ts";

function choisirTransport(base: BaseTsf): TransportProvider {
  // Le transport se choisit par configuration, jamais par déduction. Tant que
  // les paramètres CNDA manquent, `manuel` est le seul qui fonctionne — et il
  // fonctionne vraiment : le fichier s'exporte et part d'un poste raccordé au
  // Réseau SESAM-Vitale.
  const choix = Deno.env.get("TELETRANSMISSION_TRANSPORT") ?? "manuel";
  if (choix === "manuel") return new ExportManuelTransport();
  if (choix === "mock") return new MockCndaTransport((n, p) => base.appelerRpc(n, p));
  if (choix === "smtp_cnda") {
    // Le résolveur de certificat est injecté ici, et nulle part ailleurs : le
    // transport n'a aucun autre moyen d'en obtenir un.
    return new DirectCndaSmtpTransport(
      chargerConfig(),
      (adresse) => base.certificatPour(adresse),
    );
  }
  throw new Error(
    `TELETRANSMISSION_TRANSPORT doit valoir « manuel », « mock » ou « smtp_cnda », reçu « ${choix} ».`,
  );
}

function json(corps: unknown, statut = 200): Response {
  return new Response(JSON.stringify(corps, null, 2), {
    status: statut,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

/** Le transport chiffrera-t-il ? Seul le client SMTP le peut, selon sa configuration. */
function chiffrera(transport: TransportProvider): boolean {
  return transport.nom === "smtp_cnda" && chargerConfig().chiffrementContenu.mode !== "aucun";
}

async function envoyer(base: BaseTsf, transport: TransportProvider, batchId: string) {
  const { statut, corps } = await envoyerLot(base, transport, batchId, chiffrera(transport));
  return json(corps, statut);
}

/** Le corps JSON d'une requête, vide s'il n'y en a pas. */
async function corpsOptionnel(requete: Request): Promise<Record<string, unknown>> {
  const texte = await requete.text();
  if (texte.trim() === "") return {};
  try {
    const corps = JSON.parse(texte);
    if (corps && typeof corps === "object" && !Array.isArray(corps)) return corps;
  } catch { /* rendu ci-dessous */ }
  throw new DemandeInvalide("Le corps de la requête doit être un objet JSON.");
}

/** La borne `depuis`, quand elle est donnée : un instant ISO 8601 lisible. */
function borne(depuis: unknown): Date | null {
  if (depuis === undefined || depuis === null || depuis === "") return null;
  const instant = typeof depuis === "string" ? new Date(depuis) : new Date(Number.NaN);
  if (Number.isNaN(instant.getTime())) {
    throw new DemandeInvalide(`depuis doit être un instant ISO 8601, reçu « ${String(depuis)} ».`);
  }
  return instant;
}

async function relever(
  base: BaseTsf,
  transport: TransportProvider,
  options: { depuis: Date | null; apercu: boolean },
) {
  const tous = await transport.pollReturns();
  const { retenus: messages, ecartes } = options.depuis
    ? retenirDepuis(tous, options.depuis)
    : { retenus: tous, ecartes: [] };

  // L'APERÇU N'ÉCRIT RIEN : il montre ce que la relève importerait.
  if (options.apercu) {
    return json({
      apercu: true,
      depuis: options.depuis?.toISOString() ?? null,
      releves: messages.length,
      messages: await Promise.all(messages.map(apercuMessage)),
      ecartes,
    });
  }

  const releves: unknown[] = [];

  for (const message of messages) {
    // LE BRUT D'ABORD, L'ANALYSE ENSUITE. Un parseur qui échoue ne doit jamais
    // faire perdre le contenu reçu — c'est lui la pièce du dossier.
    const retour = await base.enregistrerRetour(
      message.filename,
      message.rawContent,
      message.entetes ?? {},
    );
    // L'aiguillage par famille et la consignation du résultat vivent en base,
    // où ils sont éprouvés. Ici on les appelle, on ne les refait pas.
    const analyse = await base.analyserRetour(retour.id);
    releves.push({
      remoteId: message.remoteId,
      returnFileId: retour.id,
      nature: retour.kind,
      reference: retour.reference,
      analyse,
    });
  }

  return json({ depuis: options.depuis?.toISOString() ?? null, releves: releves.length, retours: releves, ecartes });
}

/**
 * Consigne après coup un envoi accepté par le relais mais resté sans trace.
 *
 * Le sujet n'est pas fourni : il est LU dans les retours reçus depuis la borne
 * — ceux qui citent un sujet de ce lot. Un seul sujet trouvé, et la base le
 * vérifie puis le consigne ; aucun, ou plusieurs, et rien n'est écrit. La BAL
 * n'est pas importée ici : les retours le seront ensuite, et se rattacheront
 * alors au lot par leur In-Reply-To.
 */
async function reconstituer(base: BaseTsf, transport: TransportProvider, batchId: string, depuis: Date) {
  const { retenus } = retenirDepuis(await transport.pollReturns(), depuis);
  const preuves = await preuvesDuLot(retenus, (await base.enveloppeDuLot(batchId)).subject);

  if (preuves.size !== 1) {
    return json({
      reconstitue: false,
      erreur: preuves.size === 0
        ? `aucun message reçu depuis ${depuis.toISOString()} ne cite un sujet de ce lot : rien n'est consigné`
        : "plusieurs sujets de ce lot sont cités : rien n'est consigné sur une ambiguïté",
      sujets: [...preuves.keys()],
      messagesExamines: retenus.length,
    }, 422);
  }

  const [[sujet, messages]] = [...preuves];
  const identifiant = messages.map((m) => m.identifiantDeFile).find((i) => i !== "") ?? "";
  const tentative = await base.reconstituerEnvoi(
    batchId,
    sujet,
    messages,
    identifiant ? `X-Postfix-Queue-ID ${identifiant} (lu dans l'avis de remise)` : "",
  );
  return json({ reconstitue: true, sujet, preuves: messages, tentative });
}

// =============================================================================
// La campagne GIE VALID-PTV-001 v1.06.
//
//   GET  /campagne/etat                 test par test : prêt, manquant, exécutable
//   GET  /campagne/annuaire?test=&bal=  aperçu d'un test d'annuaire — n'ouvre rien
//   POST /campagne/annuaire             exécute § 5.5 { test, bal } ou § 5.6 { test }
//   POST /campagne/autorite             dépose une AC fournie par le GIE (§ 5.3)
//   POST /campagne/certificat-revoque   dépose le certificat révoqué fourni (§ 6.9.1.2/4)
//   POST /campagne/apercu               { batchId, test, phase? } — n'envoie RIEN
//   POST /campagne/envoi                { batchId, test, phase?, jeton } — envoie
//   GET  /campagne/trace                la trace de chaque exécution
//   POST /campagne/confirmer            { runId, commentaire } — constat de Validation
//   GET  /campagne/sonde-transport      relais SMTP et BAL de retour : connexion et
//                                       authentification seulement, rien d'envoyé
// =============================================================================

function optionsCampagne(): OptionsCampagne {
  let config: ConfigTransport | Error;
  try {
    config = chargerConfig();
  } catch (erreur) {
    // Une variable manquante n'est pas une panne : c'est un prérequis, que
    // l'aperçu nomme.
    config = erreur instanceof Error ? erreur : new Error(String(erreur));
  }
  const supplementaires = Deno.env.get("SMTP_ENTETES_SUPPLEMENTAIRES");
  return {
    config,
    transport: Deno.env.get("TELETRANSMISSION_TRANSPORT") ?? "manuel",
    entetesSupplementaires: supplementaires ? JSON.parse(supplementaires) as Record<string, string> : {},
  };
}

async function routerCampagne(requete: Request, chemin: string, base: BaseTsf): Promise<Response> {
  const url = new URL(requete.url);

  if (requete.method === "GET" && chemin === "/campagne/etat") {
    const { config } = optionsCampagne();
    return json({
      tests: await base.etatCampagne(),
      // Ce que la base ne voit pas : l'accès au RSV. Sans un seul secret.
      transport: config instanceof Error ? { erreur: config.message } : configLisible(config),
    });
  }

  if (requete.method === "GET" && chemin === "/campagne/sonde-transport") {
    // Joindre le relais et la BAL avec les paramètres de la fonction, sans
    // MAIL FROM ni RETR : aucun message ne part, aucun ne quitte la boîte.
    const { config } = optionsCampagne();
    if (config instanceof Error) return json({ aucunEnvoi: true, erreur: config.message }, 422);
    const [smtp, pop3] = await Promise.all([sonderSmtp(config), sonderPop3(config)]);
    const ok = smtp.authentifie && pop3.authentifie;
    return json({ aucunEnvoi: true, smtp, pop3 }, ok ? 200 : 502);
  }

  if (requete.method === "GET" && chemin === "/campagne/trace") {
    return json({ trace: await base.traceCampagne() });
  }

  if (chemin === "/campagne/annuaire") {
    if (requete.method === "GET") {
      const test = (url.searchParams.get("test") ?? "ANNUAIRE_CERTIFICAT") as TestAnnuaire;
      return json(await apercuAnnuaire(base, test, url.searchParams.get("bal"), Deno.env.get("TELETRANSMISSION_ENV") ?? ""));
    }
    if (requete.method === "POST") {
      const { test, bal } = await requete.json() as { test?: TestAnnuaire; bal?: string };
      const options = {
        sujetAttendu: lireSujetAttendu(Deno.env.get("CHIFFREMENT_SUJET_ATTENDU")),
        // Les signatures SHA-1 de l'IGC OSI de test ne sont admises que sous
        // GIE_VALIDATION : le profil se lit ici, et nulle part ailleurs.
        environnementTransport: Deno.env.get("TELETRANSMISSION_ENV") ?? "",
      };
      const rapport = test === "ANNUAIRE_LCR"
        ? await telechargerListeRevocation(base, options)
        : await acquerirCertificat(base, bal ?? "", options);
      return json(rapport, rapport.conforme ? 200 : 422);
    }
  }

  if (requete.method === "POST" && chemin === "/campagne/autorite") {
    const { certificat } = await requete.json() as { certificat?: string };
    if (!certificat) return json({ erreur: "certificat manquant (PEM ou base 64, tel que remis par le GIE)." }, 400);
    return json(await installerAutorite(base, derDepuisTexte(certificat)));
  }

  if (requete.method === "POST" && chemin === "/campagne/certificat-revoque") {
    const { test, certificat, source } = await requete.json() as { test?: string; certificat?: string; source?: string };
    if (!test || !certificat || !source) {
      return json({ erreur: "test, certificat et source sont requis : un certificat de campagne dit d'où il vient." }, 400);
    }
    return json(await deposerCertificatRevoque(base, test, derDepuisTexte(certificat), source));
  }

  if (requete.method === "POST" && (chemin === "/campagne/apercu" || chemin === "/campagne/envoi")) {
    const corps = await requete.json() as { batchId?: string; test?: string; phase?: Phase; jeton?: string };
    if (!corps.batchId || !corps.test) return json({ erreur: "batchId et test sont requis." }, 400);
    const demande = { batchId: corps.batchId, test: corps.test, phase: corps.phase ?? null };

    if (chemin === "/campagne/apercu") {
      const apercu = await preparerEnvoiCampagne(base, demande, optionsCampagne());
      return json(apercu, apercu.pret ? 200 : 422);
    }
    const resultat = await envoyerCampagne(base, { ...demande, jeton: corps.jeton ?? "" }, optionsCampagne());
    return json(resultat, resultat.envoye ? 200 : resultat.refus === "smtp" ? 502 : resultat.refus === "jeton" ? 409 : 422);
  }

  if (requete.method === "POST" && chemin === "/campagne/confirmer") {
    const { runId, commentaire } = await requete.json() as { runId?: string; commentaire?: string };
    if (!runId) return json({ erreur: "runId manquant." }, 400);
    await base.confirmerExecution(runId, commentaire ?? "");
    return json({ trace: await base.traceExecution(runId) });
  }

  return json({ erreur: "Route de campagne inconnue." }, 404);
}

Deno.serve(async (requete: Request) => {
  const chemin = new URL(requete.url).pathname.replace(/.*\/teletransmission/, "");

  try {
    const base = new BaseTsf(jetonAppelant(requete));

    // La campagne a ses propres routes. L'annuaire n'a besoin d'aucun
    // paramètre SMTP : elles ne passent donc pas par le choix du transport.
    if (chemin.startsWith("/campagne/")) {
      return await routerCampagne(requete, chemin, base);
    }

    // Sur le frontal de Validation, tout envoi est un envoi de campagne : il
    // passe par l'aperçu, et laisse sa trace. /send ne le contournera pas.
    if (requete.method === "POST" && chemin === "/send" && Deno.env.get("TELETRANSMISSION_ENV") === "GIE_VALIDATION") {
      return json({
        erreur:
          "TELETRANSMISSION_ENV=GIE_VALIDATION : les envois passent par /campagne/apercu puis /campagne/envoi, " +
          "qui vérifient les prérequis du test et consignent la trace de campagne.",
      }, 409);
    }

    const transport = choisirTransport(base);

    if (requete.method === "POST" && chemin === "/send") {
      const { batchId } = await requete.json() as { batchId?: string };
      if (!batchId) return json({ erreur: "batchId manquant." }, 400);
      return await envoyer(base, transport, batchId);
    }

    if (requete.method === "POST" && chemin === "/test-technique") {
      // Un test de recette CNDA : jamais depuis un autre profil, quoi que dise
      // la base. Elle le refuserait aussi — hors TESTCNDA0100 —, mais le
      // profil de la fonction se lit ici.
      if (Deno.env.get("TELETRANSMISSION_ENV") !== "CNDA_TEST") {
        return json({ envoye: false, refus: "le test technique ne part que sous TELETRANSMISSION_ENV=CNDA_TEST" }, 409);
      }
      const { batchId } = await corpsOptionnel(requete) as { batchId?: string };
      if (!batchId) return json({ erreur: "batchId manquant." }, 400);
      const { statut, corps } = await envoyerTestTechnique(base, transport, batchId, chiffrera(transport));
      return json(corps, statut);
    }

    if (requete.method === "POST" && chemin === "/poll") {
      // { depuis?: ISO 8601, apercu?: booléen } — sans corps, la relève d'avant.
      const corps = await corpsOptionnel(requete);
      return await relever(base, transport, { depuis: borne(corps.depuis), apercu: corps.apercu === true });
    }

    if (requete.method === "POST" && chemin === "/reconcilier") {
      const corps = await corpsOptionnel(requete);
      const depuis = borne(corps.depuis);
      if (typeof corps.batchId !== "string" || corps.batchId === "" || depuis === null) {
        return json({ erreur: "batchId et depuis sont requis : la reconstitution ne lit que les retours postérieurs à l'envoi." }, 400);
      }
      return await reconstituer(base, transport, corps.batchId, depuis);
    }

    if (requete.method === "POST" && chemin === "/repackage") {
      // Un lot rejeté ne se renvoie pas à l'identique : le Frontal refuse un
      // rang déjà reçu pendant ses 160 jours de rétention.
      const { batchId, motif } = await requete.json() as {
        batchId?: string;
        motif?: string;
      };
      if (!batchId) return json({ erreur: "batchId manquant." }, 400);
      const neuf = await base.reprendreLot(batchId, motif ?? "");
      return json({ repris: true, nouveauLot: neuf.number, batchId: neuf.id });
    }

    if (requete.method === "GET" && chemin === "/retry") {
      // Faut-il réessayer un envoi ? La réponse vient de la base, pour que le
      // worker, l'écran et l'opérateur lisent tous la même.
      const batchId = new URL(requete.url).searchParams.get("batchId");
      if (!batchId) return json({ erreur: "batchId manquant." }, 400);
      return json({ conseil: (await base.conseilDeReprise(batchId))[0] ?? null });
    }

    if (requete.method === "GET" && chemin === "/config") {
      // Diagnostic : ce que le service croit savoir, sans un seul secret.
      return json({
        transport: transport.nom,
        configuration: transport.nom === "smtp_cnda" ? configLisible(chargerConfig()) : null,
        // Ce que l'on sait analyser, et ce qui manque pour le reste.
        parseurs: new RegistreParseurs().etat(),
      });
    }

    return json({ erreur: "Route inconnue." }, 404);
  } catch (erreur) {
    if (erreur instanceof PrerequisManquants) {
      return json({ execute: false, erreur: erreur.message, manquants: erreur.manquants }, 422);
    }
    if (erreur instanceof DemandeInvalide) return json({ erreur: erreur.message }, 400);
    if (erreur instanceof ErreurLdap) {
      return json({ erreur: erreur.message, code: erreur.code, resultCode: erreur.resultCode }, 502);
    }
    const message = erreur instanceof Error ? erreur.message : String(erreur);
    // Le message d'une configuration manquante est explicite et sans secret :
    // il dit quelle variable manque, et pourquoi elle n'a pas de défaut.
    return json({ erreur: message }, 500);
  }
});
