// =============================================================================
// L'appel au service PEC+.
//
// CONTRAIREMENT À SEFi, CET APPEL EST RÉELLEMENT ÉMETTABLE
//
// PEC+ s'authentifie par identifiant et mot de passe Espace pro, pas par carte
// CPx : rien n'empêche un serveur de l'appeler. Ce module va donc jusqu'au bout,
// et refuse seulement ce qui manque vraiment — l'adresse, le numéro
// d'autorisation, les identifiants, une session encore valide.
//
// CE QUI EST JOURNALISÉ, ET CE QUI NE L'EST PAS
//
// La requête est journalisée SANS son mot de passe : `sansMotDePasse()` est
// appliqué avant que quoi que ce soit ne sorte de cette fonction, pour qu'il
// n'existe aucun chemin qui conserve l'enveloppe complète.
// =============================================================================

import { monterEnveloppe, sansMotDePasse, typeDeContenu } from "./enveloppe.ts";
import type { ContextePec } from "./enveloppe.ts";
import { erreurSsl, lireFault } from "./erreurs.ts";
import type { ErreurPec } from "./erreurs.ts";
import { aplatir, construireRequete, lireReponse } from "./message.ts";
import { PecRefus } from "./types.ts";
import type { DemandePec, DonneesPec, ReponsePec } from "./types.ts";
import type { SessionPec } from "./identifiants.ts";

export interface ReglagesAppel {
  /** Lu de `pecplus_endpoints`. Jamais écrit en dur. */
  readonly url: string;
  /** Lu de `pecplus_settings`. Vide = non délivré par le CNDA. */
  readonly numeroAutorisation: string;
  readonly delaiMs: number;
}

/** Ce qu'un appel produit, qu'il réussisse ou non. */
export interface Resultat {
  readonly messageId: string;
  /** L'enveloppe émise, mot de passe masqué. C'est elle qu'on journalise. */
  readonly requeteJournalisable: string;
  readonly reponseBrute: string | null;
  readonly reponse: ReponsePec | null;
  readonly donnees: DonneesPec | null;
  readonly erreur: ErreurPec | null;
  readonly emiseA: Date;
  readonly recueA: Date | null;
}

/** Le transport HTTP, injecté pour que les tests n'aient pas besoin du réseau. */
export type Transport = (
  url: string,
  init: { readonly method: string; readonly headers: Record<string, string>; readonly body: string },
) => Promise<{ readonly ok: boolean; readonly status: number; readonly text: () => Promise<string> }>;

const transportParDefaut: Transport = (url, init) =>
  fetch(url, init as RequestInit) as unknown as ReturnType<Transport>;

/**
 * Appelle l'opération `calculer`.
 *
 * L'ordre des refus n'est pas indifférent : on vérifie ce qui ne coûte rien
 * avant ce qui engage le compte du transporteur. La session est interrogée en
 * dernier, parce que c'est elle qui compte les échecs.
 */
export async function calculer(
  session: SessionPec,
  reglages: ReglagesAppel,
  contexte: Omit<ContextePec, "emetteur" | "dateReference" | "nirAssure" | "cleNirAssure" | "dateNaissance" | "rangNaissance" | "logiciel"> & {
    readonly logiciel: Omit<ContextePec["logiciel"], "numeroAutorisation">;
  },
  demande: DemandePec,
  messageId: string,
  transport: Transport = transportParDefaut,
  maintenant: () => Date = () => new Date(),
): Promise<Resultat> {
  if (!reglages.url) {
    throw new PecRefus(
      "url_absente",
      "Aucune adresse de téléservice n'a été fournie. Elle se lit dans " +
        "`pecplus_endpoints`, jamais dans le code.",
    );
  }
  if (!reglages.numeroAutorisation) {
    throw new PecRefus(
      "numero_autorisation_absent",
      "Le numéro d'autorisation CNDA, de type « 4 », n'est pas renseigné " +
        "(SEL-MP-010 § 3.2). Aucun appel ne peut aboutir sans lui.",
    );
  }

  // Lève `session_expiree`, `session_fermee` ou `blocage_imminent` le cas échéant.
  const identifiants = session.pourAppel(maintenant().getTime());

  const contexteComplet: ContextePec = {
    ...contexte,
    // § 3.1 : le n° d'émetteur est le login Espace pro, dans les deux contextes.
    emetteur: session.login,
    // § 3.1 : « DateRef … doit être identique à DE_PEC_006 ».
    dateReference: demande.dateRealisation,
    nirAssure: demande.nirAssure,
    cleNirAssure: demande.cleNirAssure,
    dateNaissance: demande.dateNaissance,
    rangNaissance: demande.rangNaissance,
    grandRegime: demande.grandRegime,
    logiciel: { ...contexte.logiciel, numeroAutorisation: reglages.numeroAutorisation },
  };

  const enveloppe = monterEnveloppe({
    messageId,
    contexte: contexteComplet,
    identifiants,
    corps: construireRequete(demande),
  });

  const requeteJournalisable = sansMotDePasse(enveloppe);
  const emiseA = maintenant();

  let brut: string;
  try {
    const reponse = await transport(reglages.url, {
      method: "POST",
      headers: {
        "content-type": typeDeContenu(),
        // SOAP 1.2 n'emploie pas l'en-tête SOAPAction, mais certaines passerelles
        // l'attendent encore. L'action reste portée par le Content-Type et par
        // l'en-tête WS-Addressing de l'enveloppe, qui font foi.
        accept: "application/soap+xml, text/xml",
      },
      body: enveloppe,
    });
    brut = await reponse.text();
  } catch (cause) {
    // Une erreur de transport avant toute réponse HTTP : c'est le cas 990 de
    // l'annexe A1-1, qui « ne fait pas l'objet d'une réponse HTTP/SOAP ».
    const erreur = erreurSsl(String(cause));
    session.enregistrerReponse({ positive: false }, maintenant().getTime());
    return {
      messageId, requeteJournalisable, reponseBrute: null, reponse: null,
      donnees: null, erreur, emiseA, recueA: maintenant(),
    };
  }

  const recueA = maintenant();
  const faute = lireFault(brut);

  if (faute) {
    session.enregistrerReponse(
      { positive: false, authentification: faute.authentification },
      recueA.getTime(),
    );
    return {
      messageId, requeteJournalisable, reponseBrute: brut, reponse: null,
      donnees: null, erreur: faute, emiseA, recueA,
    };
  }

  const reponse = lireReponse(brut);
  session.enregistrerReponse({ positive: true }, recueA.getTime());

  return {
    messageId, requeteJournalisable, reponseBrute: brut, reponse,
    donnees: aplatir(reponse), erreur: null, emiseA, recueA,
  };
}
