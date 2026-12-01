// =============================================================================
// RSAES-PKCS1-v1_5 sans node:crypto : juste, et indépendant du moteur.
//
// POURQUOI CE TEST EXISTE
//
// Le 15/09/2026, l'aperçu du premier test de campagne a rougi sur le
// chiffrement à blanc : « Invalid key type ». Le transport de clé passait par
// `node:crypto` (`publicEncrypt`), que le moteur Deno de Supabase Edge refuse,
// alors que ces tests, sous Node, l'acceptaient. Le calcul est désormais fait
// à la main (rsa.ts) ; ce fichier prouve qu'il est juste — une clé privée le
// déchiffre, par le calcul et par OpenSSL — et interdit à la fonction de
// revenir à `node:crypto`.
// =============================================================================

import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { generateKeyPairSync } from "node:crypto";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, it } from "node:test";

import { chiffrerRsaPkcs1v15, lireClePubliqueRsa, puissanceModulaire, versEntier, versOctets } from "../rsa.ts";

const ICI = dirname(fileURLToPath(import.meta.url));

function paire(bits: number, exposant = 65537) {
  const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: bits, publicExponent: exposant });
  const jwk = privateKey.export({ format: "jwk" }) as { n: string; e: string; d: string };
  const entier = (b64url: string) => versEntier(new Uint8Array(Buffer.from(b64url, "base64url")));
  return {
    spki: new Uint8Array(publicKey.export({ format: "der", type: "spki" })),
    pem: privateKey.export({ format: "pem", type: "pkcs8" }) as string,
    n: entier(jwk.n),
    e: entier(jwk.e),
    d: entier(jwk.d),
  };
}

/** Déchiffrement de référence, par le calcul : m = c^d mod n, puis EM lu à la main. */
function dechiffrer(c: Uint8Array, n: bigint, d: bigint, k: number) {
  const em = versOctets(puissanceModulaire(versEntier(c), d, n), k);
  const separateur = em.indexOf(0, 2);
  return { em, separateur, message: em.subarray(separateur + 1) };
}

describe("RSAES-PKCS1-v1_5 (rsa.ts)", () => {
  for (const [bits, exposant] of [[2048, 65537], [3072, 65537], [2048, 3]] as const) {
    it(`se déchiffre avec la clé privée — ${bits} bits, e=${exposant}`, () => {
      const cle = paire(bits, exposant);
      const lue = lireClePubliqueRsa(cle.spki);
      assert.equal(lue.module, cle.n);
      assert.equal(lue.exposant, cle.e);
      assert.equal(lue.taille, bits / 8);

      const cleSession = crypto.getRandomValues(new Uint8Array(16));
      const chiffre = chiffrerRsaPkcs1v15(lue, cleSession);
      assert.equal(chiffre.length, bits / 8, "le chiffré a exactement la taille du module");

      const { em, separateur, message } = dechiffrer(chiffre, cle.n, cle.d, bits / 8);
      assert.equal(em[0], 0x00);
      assert.equal(em[1], 0x02, "bloc de type 2 : chiffrement");
      assert.ok(separateur - 2 >= 8, "au moins huit octets de remplissage (RFC 8017 § 7.2.1)");
      assert.ok(em.subarray(2, separateur).every((o) => o !== 0), "remplissage fait d'octets non nuls");
      assert.deepEqual(message, cleSession);
    });
  }

  it("OpenSSL déchiffre ce que TSF chiffre", () => {
    const cle = paire(2048);
    const dossier = mkdtempSync(join(tmpdir(), "tsf-rsa-"));
    try {
      const cleSession = crypto.getRandomValues(new Uint8Array(16));
      writeFileSync(join(dossier, "cle.pem"), cle.pem);
      writeFileSync(join(dossier, "chiffre.bin"), chiffrerRsaPkcs1v15(lireClePubliqueRsa(cle.spki), cleSession));
      const clair = execFileSync("openssl", [
        "pkeyutl", "-decrypt", "-inkey", join(dossier, "cle.pem"),
        "-pkeyopt", "rsa_padding_mode:pkcs1", "-in", join(dossier, "chiffre.bin"),
      ]);
      assert.deepEqual(new Uint8Array(clair), cleSession);
    } finally {
      rmSync(dossier, { recursive: true, force: true });
    }
  });

  it("tire un remplissage neuf à chaque appel", () => {
    const lue = lireClePubliqueRsa(paire(2048).spki);
    const message = new Uint8Array(16).fill(7);
    assert.notDeepEqual(chiffrerRsaPkcs1v15(lue, message), chiffrerRsaPkcs1v15(lue, message));
  });

  it("écarte les octets nuls du tirage aléatoire", () => {
    const cle = paire(2048);
    // Un tirage à moitié fait de zéros : aucun ne doit passer dans le remplissage.
    let bascule = false;
    const aleatoire = (n: number) => Uint8Array.from({ length: n }, () => (bascule = !bascule) ? 0 : 0xa5);
    const chiffre = chiffrerRsaPkcs1v15(lireClePubliqueRsa(cle.spki), new Uint8Array([1, 2, 3]), aleatoire);
    const { em, separateur, message } = dechiffrer(chiffre, cle.n, cle.d, 256);
    assert.ok(em.subarray(2, separateur).every((o) => o === 0xa5));
    assert.deepEqual(message, new Uint8Array([1, 2, 3]));
  });

  it("refuse un message trop long pour la clé", () => {
    const lue = lireClePubliqueRsa(paire(2048).spki);
    assert.throws(() => chiffrerRsaPkcs1v15(lue, new Uint8Array(256 - 10)), /245 au plus/);
  });

  it("refuse une clé qui n'est pas RSA", () => {
    const { publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
    const spki = new Uint8Array(publicKey.export({ format: "der", type: "spki" }));
    assert.throws(() => lireClePubliqueRsa(spki), /n'est pas une clé RSA/);
  });
});

describe("La fonction ne dépend pas de node:crypto", () => {
  it("aucun fichier de la fonction n'importe node:crypto — Supabase Edge (Deno) le refuse", () => {
    const fautifs = readdirSync(join(ICI, ".."))
      .filter((f) => f.endsWith(".ts"))
      .filter((f) => /from\s+["']node:crypto["']/.test(readFileSync(join(ICI, "..", f), "utf8")));
    assert.deepEqual(fautifs, [], `node:crypto importé par : ${fautifs.join(", ")}`);
  });
});
