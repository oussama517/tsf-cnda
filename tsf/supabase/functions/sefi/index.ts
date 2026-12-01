// =============================================================================
// Point d'entrée de la fonction Edge SEFi.
//
// ELLE N'ÉMET RIEN SUR LE RÉSEAU, ET C'EST VOLONTAIRE
//
// Un appel réel à un téléservice exige une assertion PS produite à partir de la
// carte CPx (SEL-MP-015 § 3.1 et § 3.2). Aucun fournisseur d'assertion n'existe
// dans ce dépôt, et il n'en existera pas avant que le GIE ait répondu à la
// question Q4. Cette fonction sait donc PRÉPARER un message et dire ce qui
// manque ; elle refuse d'aller plus loin, nommément.
//
// ELLE EST SÉPARÉE DE `teletransmission`
//
// Deux fonctions Edge distinctes, deux déploiements distincts, aucun import de
// l'une vers l'autre. Le B2 continue de vivre dans `teletransmission`, dont ce
// module ne connaît que le nom.
// =============================================================================

import { AssertionIndisponible, SefiRefus } from "./assertion.ts";
import { B2Provider, FacturationEngine, SefiProvider } from "./engine.ts";
import { lireConfig } from "./config.ts";

declare const Deno: {
  serve(handler: (requete: Request) => Response | Promise<Response>): void;
} | undefined;

/** Le moteur, monté avec le fournisseur d'assertion par défaut : celui qui refuse. */
export function monterMoteur(): FacturationEngine {
  return new FacturationEngine(new B2Provider(), new SefiProvider(new AssertionIndisponible()));
}

function reponse(corps: unknown, statut = 200): Response {
  return new Response(JSON.stringify(corps, null, 2), {
    status: statut,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

export async function traiter(requete: Request): Promise<Response> {
  const url = new URL(requete.url);
  const moteur = monterMoteur();

  if (url.pathname.endsWith("/voies")) {
    // Lecture seule : l'appelant fournit l'état du drapeau, lu en base par la
    // couche qui l'appelle. Cette fonction ne décide pas de l'activation.
    const actif = url.searchParams.get("sefi") === "1";
    return reponse({
      defaut: moteur.defaut(),
      voies: moteur.voies({
        companyId: "",
        sefiActif: actif,
        urlSefi: "",
        contexteLps: { id: "", temps: "", version: "" },
        contexteBam: { id: "", temps: "", couverture: {}, version: "" },
      }),
    });
  }

  if (url.pathname.endsWith("/etat")) {
    const config = lireConfig();
    return reponse({
      environnement: config.environnement,
      logiciel: config.logiciel,
      assertion: "indisponible",
      motif:
        "SEL-MP-015 § 3.1 exige la lecture de la carte CPx par la CryptoLib de l'ANS. " +
        "Voir la question Q4 de supabase/QUESTIONS_GIE_SEFI.md.",
    });
  }

  return reponse(
    {
      erreur: "route_inconnue",
      message:
        "Le module SEFi n'expose que /voies et /etat. Aucun appel réel de téléservice " +
        "n'est possible tant qu'aucun fournisseur d'assertion n'est raccordé.",
    },
    404,
  );
}

/** Convertit un refus du module en réponse HTTP lisible. */
export function refusEnReponse(erreur: unknown): Response {
  if (erreur instanceof SefiRefus) {
    return reponse({ erreur: erreur.code, message: erreur.message }, 409);
  }
  return reponse({ erreur: "inattendu", message: String(erreur) }, 500);
}

if (typeof Deno !== "undefined") {
  Deno.serve(async (requete) => {
    try {
      return await traiter(requete);
    } catch (erreur) {
      return refusEnReponse(erreur);
    }
  });
}
