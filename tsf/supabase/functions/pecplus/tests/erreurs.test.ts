// =============================================================================
// Les erreurs de PEC+ et leur affichage.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import {
  CODE_INCONNU,
  CODE_SSL,
  erreurSsl,
  lireFault,
  messageAAfficher,
  messageDeRepli,
  sansPrefixe,
} from "../erreurs.ts";
import { FAUT_DROITS, FAUT_METIER, FAUT_TECHNIQUE, REPONSE_SIMPLE } from "./fixtures.ts";

describe("Le préfixe d'espace de noms", () => {
  it("est retiré, quel qu'il soit", () => {
    // « Le code erreur est préfixé par le nom de l'espace de nommage […]
    // Attention, le nom de l'espace de nommage peut varier. »
    assert.equal(sansPrefixe("soapenv:pec_ps_15"), "pec_ps_15");
    assert.equal(sansPrefixe("env:siram_40"), "siram_40");
    assert.equal(sansPrefixe("pec_ps_15"), "pec_ps_15");
  });
});

describe("Lecture d'un Fault", () => {
  it("rend null quand la réponse n'en porte pas", () => {
    assert.equal(lireFault(REPONSE_SIMPLE), null);
  });

  it("lit une erreur métier et la classe en Sender", () => {
    const e = lireFault(FAUT_METIER);
    assert.ok(e);
    assert.equal(e.code, "pec_ps_15");
    assert.equal(e.famille, "metier");
    assert.match(e.libelle, /Le NIR renseigné est inconnu/);
    assert.equal(e.authentification, false);
  });

  it("lit une erreur technique, son détail et sa sévérité", () => {
    const e = lireFault(FAUT_TECHNIQUE);
    assert.ok(e);
    assert.equal(e.code, "siram_40");
    assert.equal(e.famille, "technique");
    assert.equal(e.severite, "fatale");
    assert.match(e.detail, /pec_err_technique_900/);
    assert.match(e.detail, /Service indisponible ou en maintenance/);
  });

  it("marque siram_20 comme une erreur de droits", () => {
    // C'est le seul code de la liste qui puisse tenir à l'identifiant employé :
    // lui seul compte dans les trois essais.
    const e = lireFault(FAUT_DROITS);
    assert.equal(e?.code, "siram_20");
    assert.equal(e?.authentification, true);
  });

  it("traite une réponse illisible en erreur 999 plutôt qu'en exception", () => {
    const e = lireFault("<env:Envelope><pas");
    assert.equal(e?.code, CODE_INCONNU);
    assert.equal(e?.famille, "inconnue");
  });
});

describe("Affichage", () => {
  it("montre le libellé suivi du code entre parenthèses", () => {
    // « Le LPS affiche une fenêtre contenant le libellé de l'erreur […] sans
    // traitement, et suivi du code entre parenthèses. »
    const e = lireFault(FAUT_METIER)!;
    assert.equal(messageAAfficher(e), `${e.libelle} (pec_ps_15)`);
  });

  it("reprend mot pour mot le message de repli de l'annexe A1-3", () => {
    const m = messageDeRepli("123");
    assert.match(m, /^Service PEC\+ : une erreur est survenue lors de l'appel au service\./);
    assert.match(m, /\(Erreur code 123\)\.$/);
  });

  it("emploie 999 quand aucun code n'est fourni", () => {
    // « Si aucun code erreur n'est fourni par le système, mettre le code erreur
    // à 999. »
    assert.match(messageDeRepli(""), /\(Erreur code 999\)\./);
  });

  it("donne 990 à une erreur SSL, qui n'a pas de réponse SOAP", () => {
    const e = erreurSsl("handshake failure");
    assert.equal(e.code, CODE_SSL);
    assert.equal(e.famille, "ssl");
    assert.equal(e.libelle, "Erreur générique de connexion SSL");
  });
});
