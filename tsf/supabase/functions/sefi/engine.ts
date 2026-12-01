// =============================================================================
// FacturationEngine — deux voies, aucune interférence.
//
// CE QUE CETTE ABSTRACTION EST
//
// Une couche de SÉLECTION et de PRÉPARATION, pas une couche d'exécution. Elle
// répond à une seule question : « pour cette facture, quelle voie, et quel plan
// d'envoi ? » Elle ne transmet rien elle-même.
//
// CE QU'ELLE N'EST PAS, ET POURQUOI
//
// Elle ne réimplémente pas le B2. `B2Provider` ne contient pas une ligne de
// sérialisation, de mise en lot ou de chiffrement : il NOMME la chaîne existante
// — la fonction `build_b2_file_grouped` et la fonction Edge `teletransmission` —
// et rend un plan qui dit de l'appeler. C'est la seule façon d'avoir une
// abstraction utile sans toucher à du code gelé.
//
// L'INDÉPENDANCE DES DEUX VOIES, PAR CONSTRUCTION
//
// Les fournisseurs ne partagent aucun état. `B2Provider.disponible()` ne lit
// aucun réglage SEFi — il rend `true`, point. Interroger la voie SEFi, l'activer
// ou la désactiver ne peut donc pas changer la réponse de la voie B2 : il n'y a
// pas de chemin par lequel cela pourrait arriver. Les instances sont gelées pour
// que ce ne soit pas seulement vrai aujourd'hui.
// =============================================================================

import { SefiRefus } from "./assertion.ts";
import type { Assertions, FournisseurAssertion } from "./assertion.ts";
import { ACTIONS, monterEnveloppe, typeDeContenu } from "./enveloppe.ts";
import type { ActionSefi, ContexteBam, ContexteLps } from "./enveloppe.ts";
import { soumettre, valider } from "./messages.ts";
import type { Fel } from "./types.ts";

export type NomVoie = "b2" | "sefi";

/** Ce qu'une voie rend : de quoi émettre, sans avoir émis. */
export type Plan =
  | {
      readonly voie: "b2";
      /** La fonction SQL qui construit le fichier. Elle n'est pas appelée ici. */
      readonly rpc: string;
      /** La fonction Edge qui transmet. Elle n'est pas appelée ici non plus. */
      readonly fonctionEdge: string;
      readonly note: string;
    }
  | {
      readonly voie: "sefi";
      readonly action: ActionSefi;
      readonly url: string;
      readonly typeDeContenu: string;
      readonly corps: string;
      readonly messageId: string;
    };

export interface ContexteAppel {
  readonly companyId: string;
  /** Lu de `sefi_settings.enabled`. La voie B2 ne le consulte jamais. */
  readonly sefiActif: boolean;
  /** Lu de `sefi_endpoints`. Jamais écrit en dur. */
  readonly urlSefi: string;
  readonly contexteLps: ContexteLps;
  readonly contexteBam: ContexteBam;
}

export interface Provider {
  readonly nom: NomVoie;
  disponible(ctx: ContexteAppel): boolean;
  motif(ctx: ContexteAppel): string;
}

// ---------------------------------------------------------------------------
// Voie B2
// ---------------------------------------------------------------------------

export class B2Provider implements Provider {
  readonly nom = "b2" as const;

  /**
   * Toujours vrai. Aucun argument n'est lu.
   *
   * FACT-SFG-032 RG_FTE299 fait de la B2 le mode de repli du système FTE, et
   * PDT-INF-293 impose d'y revenir dès qu'un critère de périmètre n'est pas
   * rempli. Une voie de repli qui pourrait être fermée par un réglage de la
   * voie principale ne serait pas une voie de repli.
   */
  disponible(): boolean {
    return true;
  }

  motif(): string {
    return "Voie B2, homologuée et gelée. Disponible en toutes circonstances, et " +
      "indépendante de tout réglage SEFi.";
  }

  /**
   * Le plan B2 : il désigne la chaîne existante, il ne la remplace pas.
   *
   * Rien de ce que fait le moteur B2 n'est reproduit ici — ni la mise en lot,
   * ni le Type 000, ni le regroupement par organisme destinataire, ni le
   * chiffrement de transport.
   */
  preparer(): Plan {
    return {
      voie: "b2",
      rpc: "build_b2_file_grouped",
      fonctionEdge: "teletransmission",
      note:
        "Chaîne B2 inchangée. Ce plan la désigne : il n'en duplique aucune étape, " +
        "et le module SEFi n'appelle rien de son code.",
    };
  }
}

// ---------------------------------------------------------------------------
// Voie SEFi
// ---------------------------------------------------------------------------

export class SefiProvider implements Provider {
  readonly nom = "sefi" as const;

  readonly #assertions: FournisseurAssertion;

  constructor(assertions: FournisseurAssertion) {
    this.#assertions = assertions;
  }

  disponible(ctx: ContexteAppel): boolean {
    return ctx.sefiActif;
  }

  motif(ctx: ContexteAppel): string {
    return ctx.sefiActif
      ? "Voie SEFi activée pour cette société."
      : "Voie SEFi désactivée. C'est l'état par défaut du drapeau.";
  }

  /**
   * Prépare un appel WS_FT2 ou WS_FT3.
   *
   * Refuse trois fois plutôt qu'une :
   *   * si le drapeau est baissé ;
   *   * si aucune URL n'a été fournie — jamais de valeur en dur ;
   *   * si le fournisseur d'assertion refuse, ce qu'il fait tant que la
   *     question de la carte CPx n'est pas tranchée.
   */
  async preparer(
    ctx: ContexteAppel,
    action: ActionSefi,
    fel: Fel,
    messageId: string,
  ): Promise<Plan> {
    if (!this.disponible(ctx)) {
      throw new SefiRefus(
        "sefi_desactive",
        "La voie SEFi n'est pas activée pour cette société.",
      );
    }
    if (!ctx.urlSefi) {
      throw new SefiRefus(
        "url_absente",
        "Aucune adresse de téléservice n'a été fournie. Elle se lit dans " +
          "`sefi_endpoints`, jamais dans le code.",
      );
    }

    const assertions: Assertions = await this.#assertions.obtenir({
      identifiantFacturation: fel.psFacturant.numero,
      operation: ACTIONS[action],
    });

    const corps = action === "controlerRecevabilite" ? soumettre(fel) : valider(fel);

    return {
      voie: "sefi",
      action,
      url: ctx.urlSefi,
      typeDeContenu: typeDeContenu(action),
      messageId,
      corps: monterEnveloppe({
        action,
        messageId,
        assertions,
        contexteLps: ctx.contexteLps,
        contexteBam: ctx.contexteBam,
        corps,
      }),
    };
  }
}

// ---------------------------------------------------------------------------
// Le moteur
// ---------------------------------------------------------------------------

export interface EtatVoie {
  readonly voie: NomVoie;
  readonly disponible: boolean;
  readonly motif: string;
}

export class FacturationEngine {
  readonly #b2: B2Provider;
  readonly #sefi: SefiProvider;

  constructor(b2: B2Provider, sefi: SefiProvider) {
    this.#b2 = b2;
    this.#sefi = sefi;
    Object.freeze(this);
  }

  get b2(): B2Provider {
    return this.#b2;
  }

  get sefi(): SefiProvider {
    return this.#sefi;
  }

  /** L'état des deux voies. Lecture pure : rien n'est modifié. */
  voies(ctx: ContexteAppel): readonly EtatVoie[] {
    return Object.freeze([
      { voie: "b2" as const, disponible: this.#b2.disponible(), motif: this.#b2.motif() },
      {
        voie: "sefi" as const,
        disponible: this.#sefi.disponible(ctx),
        motif: this.#sefi.motif(ctx),
      },
    ]);
  }

  /**
   * Choisit une voie.
   *
   * Choisir ne fait RIEN d'autre que rendre le fournisseur demandé : aucune
   * écriture, aucun effet de bord, aucune bascule. Demander SEFi ne ferme pas
   * le B2, et demander le B2 ne désactive pas SEFi.
   */
  choisir(voie: NomVoie, ctx: ContexteAppel): Provider {
    if (voie === "b2") return this.#b2;
    if (!this.#sefi.disponible(ctx)) {
      throw new SefiRefus("sefi_desactive", this.#sefi.motif(ctx));
    }
    return this.#sefi;
  }

  /**
   * La voie par défaut.
   *
   * Toujours la B2, y compris quand SEFi est activé : le corpus fait de la FEL
   * une possibilité, jamais une obligation, et le repli vers B2 doit rester le
   * comportement qu'on obtient sans rien demander.
   */
  defaut(): NomVoie {
    return "b2";
  }
}
