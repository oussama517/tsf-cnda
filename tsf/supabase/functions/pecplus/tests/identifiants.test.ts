// =============================================================================
// La session PEC+ : les trois règles de SEL-MP-010 § 3.1.
//
// Ce ne sont pas des règles de confort. La première protège le compte du
// transporteur — un troisième mot de passe refusé le bloque —, la troisième
// protège son mot de passe.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import {
  ECHECS_AVANT_BLOCAGE,
  IdentifiantsIndisponibles,
  PLAFOND_SESSION_MINUTES,
  SessionPec,
} from "../identifiants.ts";
import { PecRefus } from "../types.ts";

const IDS = { login: "992512345", motDePasse: "un-mot-de-passe-de-test" };
const T0 = 1_700_000_000_000;

describe("Ouverture de session", () => {
  it("refuse un identifiant vide", () => {
    assert.throws(
      () => new SessionPec({ login: "  ", motDePasse: "x" }),
      (e: unknown) => (e as PecRefus).code === "login_absent",
    );
  });

  it("refuse un mot de passe vide", () => {
    assert.throws(
      () => new SessionPec({ login: "a", motDePasse: "" }),
      (e: unknown) => (e as PecRefus).code === "mot_de_passe_absent",
    );
  });

  it("refuse un délai d'inactivité au-delà de trente minutes", () => {
    // « La durée de déconnexion automatique peut être paramétrable sur le poste
    // dans la limite des 30 mn. » La limite est haute, pas indicative.
    assert.equal(PLAFOND_SESSION_MINUTES, 30);
    assert.throws(
      () => new SessionPec(IDS, 31),
      (e: unknown) => (e as PecRefus).code === "delai_session_invalide",
    );
    assert.doesNotThrow(() => new SessionPec(IDS, 30));
  });
});

describe("Les trois essais", () => {
  it("refuse le troisième appel après deux échecs d'authentification", () => {
    // « 3 saisies erronées consécutives du mot de passe bloquent l'accès au
    // service. » Le troisième essai n'est pas une chance de plus : c'est ce qui
    // bloque le compte. On ne l'émet pas.
    const s = new SessionPec(IDS, 30, T0);
    s.pourAppel(T0);
    s.enregistrerReponse({ positive: false, authentification: true }, T0);
    s.pourAppel(T0);
    s.enregistrerReponse({ positive: false, authentification: true }, T0);

    assert.equal(s.echecsConsecutifs, ECHECS_AVANT_BLOCAGE - 1);
    assert.throws(() => s.pourAppel(T0), (e: unknown) => {
      assert.equal((e as PecRefus).code, "blocage_imminent");
      assert.match((e as Error).message, /Espace pro/);
      return true;
    });
  });

  it("ne compte pas une erreur métier dans les essais", () => {
    // Un NIR inconnu n'est pas un mot de passe refusé : le compter bloquerait
    // le transporteur pour une faute de saisie du bénéficiaire.
    const s = new SessionPec(IDS, 30, T0);
    for (let i = 0; i < 5; i++) {
      s.pourAppel(T0);
      s.enregistrerReponse({ positive: false, authentification: false }, T0);
    }
    assert.equal(s.echecsConsecutifs, 0);
    assert.doesNotThrow(() => s.pourAppel(T0));
  });

  it("remet le compteur à zéro après une réponse positive", () => {
    const s = new SessionPec(IDS, 30, T0);
    s.pourAppel(T0);
    s.enregistrerReponse({ positive: false, authentification: true }, T0);
    assert.equal(s.echecsConsecutifs, 1);
    s.pourAppel(T0);
    s.enregistrerReponse({ positive: true }, T0);
    assert.equal(s.echecsConsecutifs, 0);
  });
});

describe("Conservation du couple", () => {
  it("ne le déclare conservable qu'après la première réponse positive", () => {
    // « Ce couple ne doit être stocké en mémoire au niveau du LPS qu'après la
    // réponse positive à la première requête du service. »
    const s = new SessionPec(IDS, 30, T0);
    assert.equal(s.conservable(), false);
    s.pourAppel(T0);
    s.enregistrerReponse({ positive: false, authentification: true }, T0);
    assert.equal(s.conservable(), false);
    s.enregistrerReponse({ positive: true }, T0);
    assert.equal(s.conservable(), true);
  });

  it("cesse de le déclarer conservable une fois la session fermée", () => {
    const s = new SessionPec(IDS, 30, T0);
    s.enregistrerReponse({ positive: true }, T0);
    s.fermer();
    assert.equal(s.conservable(), false);
  });
});

describe("Expiration", () => {
  it("expire au-delà du délai d'inactivité", () => {
    const s = new SessionPec(IDS, 30, T0);
    assert.equal(s.active(T0 + 29 * 60_000), true);
    assert.equal(s.active(T0 + 30 * 60_000), false);
  });

  it("repousse l'expiration à chaque appel", () => {
    const s = new SessionPec(IDS, 10, T0);
    s.pourAppel(T0 + 9 * 60_000);
    assert.equal(s.active(T0 + 18 * 60_000), true);
  });

  it("ferme la session quand un appel arrive trop tard, et refuse", () => {
    const s = new SessionPec(IDS, 10, T0);
    assert.throws(
      () => s.pourAppel(T0 + 11 * 60_000),
      (e: unknown) => (e as PecRefus).code === "session_expiree",
    );
    assert.throws(
      () => s.pourAppel(T0 + 11 * 60_000),
      (e: unknown) => (e as PecRefus).code === "session_fermee",
    );
  });
});

describe("Le fournisseur par défaut", () => {
  it("refuse, et dit où vivent les identifiants", async () => {
    await assert.rejects(
      () => new IdentifiantsIndisponibles().obtenir(),
      (e: unknown) => {
        assert.equal((e as PecRefus).code, "identifiants_indisponibles");
        assert.match((e as Error).message, /non volatile/);
        return true;
      },
    );
  });
});
