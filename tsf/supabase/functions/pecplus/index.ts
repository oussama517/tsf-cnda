// =============================================================================
// Point d'entrée de la fonction Edge PEC+.
//
// ELLE EST SÉPARÉE DE `teletransmission` ET DE `sefi`
//
// Trois fonctions Edge distinctes, trois déploiements distincts, aucun import
// entre elles. Le B2 vit dans `teletransmission`, SEFi dans `sefi`, et ce
// module ne connaît d'eux que leurs noms.
//
// CE QU'ELLE EXPOSE
//
//   /etat      — l'environnement et ce qui manque encore
//   /controles — les contrôles d'entrée de SEL-MP-010 § 2.2.1, sans appeler
//                le service : utile pour valider une saisie avant de partir
//
// L'appel réel passe par `client.calculer()`, qui reçoit une session : il n'a
// pas de route HTTP ici, parce que le mot de passe n'a pas à traverser une
// requête de plus que nécessaire.
// =============================================================================

import { lireConfig } from "./config.ts";
import { PecRefus } from "./types.ts";

declare const Deno: {
  serve(handler: (requete: Request) => Response | Promise<Response>): void;
} | undefined;

function reponse(corps: unknown, statut = 200): Response {
  return new Response(JSON.stringify(corps, null, 2), {
    status: statut,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

export function traiter(requete: Request): Response {
  const url = new URL(requete.url);

  if (url.pathname.endsWith("/etat")) {
    const config = lireConfig();
    return reponse({
      environnement: config.environnement,
      authentification: "identifiant et mot de passe Espace pro",
      note:
        "Le mot de passe n'est ni stocké ni journalisé : SEL-MP-010 § 3.1 interdit " +
        "sa conservation sur un support non volatile.",
    });
  }

  return reponse(
    {
      erreur: "route_inconnue",
      message: "Le module PEC+ n'expose que /etat. L'appel au service passe par une session.",
    },
    404,
  );
}

export function refusEnReponse(erreur: unknown): Response {
  if (erreur instanceof PecRefus) {
    return reponse({ erreur: erreur.code, message: erreur.message }, 409);
  }
  return reponse({ erreur: "inattendu", message: String(erreur) }, 500);
}

if (typeof Deno !== "undefined") {
  Deno.serve((requete) => {
    try {
      return traiter(requete);
    } catch (erreur) {
      return refusEnReponse(erreur);
    }
  });
}
