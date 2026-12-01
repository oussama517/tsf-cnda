// =============================================================================
// L'identifiant et le mot de passe Espace pro.
//
// C'EST LA DIFFÉRENCE AVEC SEFi, ET ELLE CHANGE TOUT
//
// PEC+ ne demande aucune carte. FACT-SFG-037 § 2.1 : « les Transporteurs doivent
// être identifiés sur Espace pro par un identifiant et un mot de passe avant de
// pouvoir accéder au service d'aide à la prise en charge PEC+ avec le même
// identifiant mot de passe ». Le service est donc appelable depuis un serveur,
// ce que SEFi n'est pas.
//
// TROIS RÈGLES DU GUIDE, ET ELLES SONT TOUTES CONTRAIGNANTES
//
// SEL-MP-010 § 3.1 :
//
//   1. « Attention, 3 saisies erronées consécutives du mot de passe bloquent
//      l'accès au service. » Un troisième essai après deux échecs n'est donc pas
//      une tentative de plus : c'est ce qui bloque le compte du transporteur.
//      Ce module refuse de l'émettre.
//
//   2. « Ce couple identifiant / mot de passe ne doit être stocké en mémoire au
//      niveau du LPS qu'APRÈS la réponse positive à la première requête du
//      service. » Tant qu'aucune réponse positive n'est revenue, rien n'est
//      retenu.
//
//   3. « Le couple identifiant / mot de passe ne doit pas être conservé sans
//      protection sur le disque dur de l'utilisateur, ni sur tout autre système
//      de stockage non volatile. » Une base de données EST un stockage non
//      volatile : le mot de passe ne traverse jamais la nôtre, et il n'existe
//      aucune colonne pour l'accueillir.
//
// Enfin : « déconnexion automatique après 30 mn maximum d'inactivité ; la durée
// de déconnexion automatique peut être paramétrable sur le poste dans la limite
// des 30 mn ».
// =============================================================================

import { PecRefus } from "./types.ts";

export const PLAFOND_SESSION_MINUTES = 30;
export const ECHECS_AVANT_BLOCAGE = 3;

export interface Identifiants {
  readonly login: string;
  readonly motDePasse: string;
}

/**
 * Une session PEC+ vivante.
 *
 * Le mot de passe n'existe que dans ce champ privé, pour la durée de la
 * session. Aucune méthode ne le rend : il ne sort que vers le monteur
 * d'enveloppe, au moment de l'appel.
 */
export class SessionPec {
  readonly login: string;
  readonly #motDePasse: string;
  readonly #timeoutMs: number;

  #derniereActivite: number;
  #echecsConsecutifs = 0;
  #premiereReponsePositive = false;
  #fermee = false;

  constructor(
    identifiants: Identifiants,
    timeoutMinutes: number = PLAFOND_SESSION_MINUTES,
    maintenant: number = Date.now(),
  ) {
    if (!identifiants.login.trim()) {
      throw new PecRefus("login_absent", "L'identifiant Espace pro est vide.");
    }
    if (!identifiants.motDePasse) {
      throw new PecRefus("mot_de_passe_absent", "Le mot de passe Espace pro est vide.");
    }
    if (timeoutMinutes < 1 || timeoutMinutes > PLAFOND_SESSION_MINUTES) {
      throw new PecRefus(
        "delai_session_invalide",
        `Le délai d'inactivité doit tenir entre 1 et ${PLAFOND_SESSION_MINUTES} minutes ` +
          "(SEL-MP-010 § 3.1 : « dans la limite des 30 mn »).",
      );
    }
    this.login = identifiants.login.trim();
    this.#motDePasse = identifiants.motDePasse;
    this.#timeoutMs = timeoutMinutes * 60_000;
    this.#derniereActivite = maintenant;
  }

  /** Vrai quand la session est encore utilisable. */
  active(maintenant: number = Date.now()): boolean {
    if (this.#fermee) return false;
    return maintenant - this.#derniereActivite < this.#timeoutMs;
  }

  /**
   * Les identifiants à porter dans l'en-tête, pour UN appel.
   *
   * Refuse dans trois cas, et chacun protège quelque chose :
   *   * session expirée — le guide impose la déconnexion ;
   *   * session fermée — l'utilisateur s'est déconnecté ;
   *   * deux échecs déjà essuyés — un troisième bloquerait le compte.
   */
  pourAppel(maintenant: number = Date.now()): Identifiants {
    if (this.#fermee) {
      throw new PecRefus("session_fermee", "La session PEC+ a été fermée.");
    }
    if (!this.active(maintenant)) {
      this.fermer();
      throw new PecRefus(
        "session_expiree",
        "La session PEC+ a dépassé son délai d'inactivité et a été fermée " +
          "(SEL-MP-010 § 3.1).",
      );
    }
    if (this.#echecsConsecutifs >= ECHECS_AVANT_BLOCAGE - 1) {
      throw new PecRefus(
        "blocage_imminent",
        `Deux mots de passe consécutifs ont été refusés. Un troisième essai bloquerait ` +
          `l'accès au service (SEL-MP-010 § 3.1). Le transporteur doit reprendre la main ` +
          `depuis Espace pro avant tout nouvel appel.`,
      );
    }
    this.#derniereActivite = maintenant;
    return { login: this.login, motDePasse: this.#motDePasse };
  }

  /**
   * À appeler après chaque réponse.
   *
   * `authentification` distingue un refus d'identifiants d'une erreur métier :
   * seul le premier compte dans les trois essais.
   */
  enregistrerReponse(
    resultat: { readonly positive: boolean; readonly authentification?: boolean },
    maintenant: number = Date.now(),
  ): void {
    this.#derniereActivite = maintenant;
    if (resultat.positive) {
      this.#echecsConsecutifs = 0;
      // Règle 2 : ce n'est qu'ici que le couple mérite d'être retenu.
      this.#premiereReponsePositive = true;
      return;
    }
    if (resultat.authentification) this.#echecsConsecutifs += 1;
  }

  /**
   * Vrai quand une première réponse positive est revenue.
   *
   * C'est la seule condition qui autorise à conserver le couple en mémoire
   * au-delà de l'appel en cours.
   */
  conservable(): boolean {
    return this.#premiereReponsePositive && !this.#fermee;
  }

  get echecsConsecutifs(): number {
    return this.#echecsConsecutifs;
  }

  /** Ferme la session. Le mot de passe cesse d'être accessible. */
  fermer(): void {
    this.#fermee = true;
  }
}

/**
 * Le port par lequel une session obtient ses identifiants.
 *
 * Il n'existe aucune implémentation qui les lise en base : il n'y a rien à y
 * lire. Ils viennent de la saisie du transporteur, au démarrage de sa session.
 */
export interface FournisseurIdentifiants {
  obtenir(): Promise<Identifiants>;
}

/** Le fournisseur par défaut : il refuse, et dit où les identifiants vivent. */
export class IdentifiantsIndisponibles implements FournisseurIdentifiants {
  obtenir(): Promise<Identifiants> {
    return Promise.reject(
      new PecRefus(
        "identifiants_indisponibles",
        "Aucun identifiant Espace pro n'a été fourni. Ils sont saisis par le transporteur " +
          "au démarrage de sa session et ne sont jamais lus en base : SEL-MP-010 § 3.1 " +
          "interdit leur conservation sur un support non volatile.",
      ),
    );
  }
}
