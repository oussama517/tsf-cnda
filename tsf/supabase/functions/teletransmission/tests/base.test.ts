// =============================================================================
// L'accès à la base, avec le jeton de l'utilisateur.
//
// POURQUOI CE TEST EXISTE
//
// Le transport appelait la base avec la clé `service_role`. Or les fonctions
// qu'il appelle — contrôle avant envoi, journal, sélection du certificat,
// import des retours, reprise de lot — déduisent la société de la session et
// refusent quand il n'y en a pas. La clé de service n'en porte aucune : le
// premier envoi réel aurait échoué au contrôle avant envoi.
//
// Aucune suite SQL ne pouvait le voir, elles simulent toujours une session. Ce
// test regarde donc ce que le transport ENVOIE réellement à PostgREST.
// =============================================================================

import { strict as assert } from "node:assert";
import { afterEach, beforeEach, describe, it } from "node:test";

import { BaseTsf, jetonAppelant } from "../db.ts";

const ENV: Record<string, string> = {
  SUPABASE_URL: "https://projet.exemple.invalid/",
  SUPABASE_ANON_KEY: "cle-anonyme-de-laboratoire",
  SUPABASE_SERVICE_ROLE_KEY: "cle-de-service-de-laboratoire",
};
const env = (nom: string) => ENV[nom];

interface Appel {
  url: string;
  entetes: Record<string, string>;
  corps: string | null;
}

let appels: Appel[] = [];
let reponse: unknown = [];
const fetchOrigine = globalThis.fetch;

beforeEach(() => {
  appels = [];
  reponse = [];
  globalThis.fetch = ((url: string, init: RequestInit = {}) => {
    appels.push({
      url: String(url),
      entetes: Object.fromEntries(
        Object.entries((init.headers ?? {}) as Record<string, string>)
          .map(([k, v]) => [k.toLowerCase(), v]),
      ),
      corps: (init.body as string) ?? null,
    });
    return Promise.resolve(new Response(JSON.stringify(reponse), { status: 200 }));
  }) as typeof fetch;
});

afterEach(() => {
  globalThis.fetch = fetchOrigine;
});

describe("Le jeton relayé à la base", () => {
  it("est celui de l'utilisateur, jamais la clé de service", async () => {
    const base = new BaseTsf("jeton-utilisateur", env);
    await base.controlerAvantEnvoi("00000000-0000-0000-0000-000000000001");

    assert.equal(appels.length, 1);
    const a = appels[0];
    assert.equal(a.entetes["authorization"], "Bearer jeton-utilisateur");
    assert.equal(a.entetes["apikey"], ENV.SUPABASE_ANON_KEY);
    assert.ok(
      !JSON.stringify(a).includes(ENV.SUPABASE_SERVICE_ROLE_KEY),
      "la clé de service ne doit apparaître dans aucune requête",
    );
    assert.equal(a.url, "https://projet.exemple.invalid/rest/v1/rpc/b2_file_preflight");
  });

  it("s'applique aussi à la lecture du fichier figé", async () => {
    reponse = [{ filename: "f.b2", content: "000TP" + " ".repeat(123), sha256: "a".repeat(64), record_count: 1 }];
    const base = new BaseTsf("jeton-utilisateur", env);
    await base.fichierDuLot("00000000-0000-0000-0000-000000000001");
    assert.equal(appels[0].entetes["authorization"], "Bearer jeton-utilisateur");
    assert.equal(appels[0].entetes["apikey"], ENV.SUPABASE_ANON_KEY);
  });

  it("s'applique à la sélection du certificat", async () => {
    reponse = [{
      certificate_id: null, der_base64: null, autorites_base64: [], crl_base64: null,
      fingerprint: "", serial: "", bal: "01996@996.01.rss.fr", revocation_source: "",
      retenu: false, motif: "Aucun certificat.",
    }];
    const base = new BaseTsf("jeton-utilisateur", env);
    const choix = await base.certificatPour("01996@996.01.rss.fr");
    assert.equal(choix.retenu, false);
    assert.equal(appels[0].entetes["authorization"], "Bearer jeton-utilisateur");
  });

  it("lit la réponse vide d'une fonction « returns void » sans échouer", async () => {
    // PostgREST répond 204 sans corps : c'est ce que rend gie_campaign_confirm.
    globalThis.fetch = ((url: string, init: RequestInit = {}) => {
      appels.push({ url: String(url), entetes: {}, corps: (init.body as string) ?? null });
      return Promise.resolve(new Response(null, { status: 204 }));
    }) as typeof fetch;
    const base = new BaseTsf("jeton-utilisateur", env);
    await base.confirmerExecution("00000000-0000-0000-0000-000000000001", "Constat de Validation");
    assert.equal(appels[0].url, "https://projet.exemple.invalid/rest/v1/rpc/gie_campaign_confirm");
    assert.deepEqual(JSON.parse(appels[0].corps!), {
      p_run_id: "00000000-0000-0000-0000-000000000001",
      p_commentaire: "Constat de Validation",
    });
  });

  it("refuse la clé de service passée comme jeton, et dit pourquoi", () => {
    assert.throws(
      () => new BaseTsf(ENV.SUPABASE_SERVICE_ROLE_KEY, env),
      /ne porte aucune société/,
    );
  });

  it("exige la clé anonyme pour l'en-tête apikey", () => {
    assert.throws(
      () => new BaseTsf("jeton", (n) => (n === "SUPABASE_URL" ? ENV.SUPABASE_URL : undefined)),
      /SUPABASE_ANON_KEY/,
    );
  });
});

describe("Le jeton de la requête", () => {
  it("se lit dans l'en-tête Authorization", () => {
    const r = new Request("https://x.invalid/teletransmission/send", {
      headers: { Authorization: "Bearer abc.def.ghi" },
    });
    assert.equal(jetonAppelant(r), "abc.def.ghi");
  });

  it("manque : refus explicite plutôt qu'un « authentication required » tardif", () => {
    const r = new Request("https://x.invalid/teletransmission/send");
    assert.throws(() => jetonAppelant(r), /aucun jeton d'utilisateur/);
  });
});
