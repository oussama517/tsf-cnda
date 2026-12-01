// =============================================================================
// Relève bornée dans le temps, et sujets cités par les retours.
//
// POURQUOI CE MODULE
//
// La BAL 992521013@b2.investhk.fr sert deux campagnes : GIE (société HK
// INVEST) et CNDA (société de test CNDA). La relève importe chaque message dans
// la société de l'utilisateur connecté, et le classeur de la base rattache un
// retour à un lot par l'identification de fichier du type 000 : relever
// l'arriéré GIE sous la société CNDA y recopierait des retours GIE, dont l'un
// pourrait se rattacher au LOT-2026-001 de la recette CNDA, qui porte le même
// identifiant « 001 ».
//
// La relève accepte donc une borne : `depuis`. Un message antérieur, ou dont la
// date est illisible, n'est pas importé — il reste dans la BAL, que la relève
// ne vide pas, et il est nommé dans la réponse : rien n'est écarté en silence.
//
// Les retours citent le sujet de l'aller : l'avis de remise en reprend les
// en-têtes (RET=HDRS), le message de service le porte en In-Reply-To
// (RG_PR601). C'est par eux qu'un envoi resté sans trace se reconstitue.
// =============================================================================

import type { MessageRecu } from "./transport.ts";

export interface MessageEcarte {
  readonly remoteId: string;
  readonly date: string;
  readonly motif: string;
}

/** Ne retient que les messages datés de `depuis` ou après. */
export function retenirDepuis(
  messages: readonly MessageRecu[],
  depuis: Date,
): { retenus: MessageRecu[]; ecartes: MessageEcarte[] } {
  const retenus: MessageRecu[] = [];
  const ecartes: MessageEcarte[] = [];
  for (const message of messages) {
    const date = message.entetes?.["Date"] ?? "";
    const instant = Date.parse(date);
    if (Number.isNaN(instant)) {
      // Sans date, rien ne prouve que le message est de cette campagne.
      ecartes.push({ remoteId: message.remoteId, date, motif: "date absente ou illisible" });
    } else if (instant < depuis.getTime()) {
      ecartes.push({ remoteId: message.remoteId, date, motif: "antérieur à la borne" });
    } else {
      retenus.push(message);
    }
  }
  return { retenus, ecartes };
}

/** Les sujets au profil « autres PS » que cite un message, sans doublon. */
export function sujetsCites(brut: string): string[] {
  return [...new Set(brut.match(/IR\/[0-9]+\/[0-9]{19}\/[0-9]{5}/g) ?? [])];
}

/**
 * L'identifiant de file que rapporte un avis de remise, quand il y figure
 * (Postfix l'écrit en « X-Postfix-Queue-ID »). Lu, jamais déduit.
 */
export function identifiantDeFile(brut: string): string {
  return brut.match(/^X-Postfix-Queue-ID:\s*(\S+)/im)?.[1] ?? "";
}

/** L'empreinte du brut, calculée comme celle de `import_return_file`. */
export async function empreinte(brut: string): Promise<string> {
  const octets = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(brut));
  return [...new Uint8Array(octets)].map((o) => o.toString(16).padStart(2, "0")).join("");
}

/** Ce qu'un aperçu montre d'un message, sans rien importer. */
export async function apercuMessage(message: MessageRecu) {
  const e = message.entetes ?? {};
  return {
    remoteId: message.remoteId,
    date: e["Date"] ?? "",
    de: e["From"] ?? "",
    sujet: e["Subject"] ?? "",
    enReponseA: e["In-Reply-To"] ?? "",
    descriptionContenu: e["Content-Description"] ?? "",
    messageId: e["Message-ID"] ?? "",
    octets: new TextEncoder().encode(message.rawContent).length,
    sha256: await empreinte(message.rawContent),
    sujetsCites: sujetsCites(message.rawContent),
    identifiantDeFile: identifiantDeFile(message.rawContent),
  };
}

/**
 * Parmi les messages retenus, ceux qui citent un sujet de CE lot — même
 * émetteur, même nombre de factures, compostage quelconque. Rend chaque sujet
 * trouvé avec les messages qui le citent.
 */
export async function preuvesDuLot(
  retenus: readonly MessageRecu[],
  sujetDuLot: string,
): Promise<Map<string, Awaited<ReturnType<typeof apercuMessage>>[]>> {
  const [, exercice, , nombre] = sujetDuLot.split("/");
  const motif = new RegExp(`^IR/${exercice}/[0-9]{19}/${nombre}$`);
  const preuves = new Map<string, Awaited<ReturnType<typeof apercuMessage>>[]>();
  for (const message of retenus) {
    for (const sujet of sujetsCites(message.rawContent)) {
      if (!motif.test(sujet)) continue;
      preuves.set(sujet, [...(preuves.get(sujet) ?? []), await apercuMessage(message)]);
    }
  }
  return preuves;
}
