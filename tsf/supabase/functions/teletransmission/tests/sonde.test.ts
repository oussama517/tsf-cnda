// =============================================================================
// La sonde de transport : joindre, s'authentifier, et RIEN D'AUTRE.
//
// POURQUOI CE TEST EXISTE
//
// La sonde parle au relais SMTP et à la BAL de retour de HK INVEST avec les
// vrais paramètres de la fonction. Elle n'a de valeur que si elle ne peut RIEN
// envoyer et RIEN retirer. Ce test le vérifie du côté des serveurs : de faux
// Postfix et Dovecot, sur de vraies sockets locales, notent chaque commande
// reçue — et l'on vérifie qu'aucune n'est MAIL, RCPT, DATA, RETR ni DELE.
// =============================================================================

import { strict as assert } from "node:assert";
import * as net from "node:net";
import { after, before, describe, it } from "node:test";

import type { ConfigTransport } from "../config.ts";
import { type OuvrirSonde, sonderPop3, sonderSmtp } from "../sonde.ts";

const MOT_DE_PASSE = "secret-de-laboratoire-xyz";

interface Faux {
  serveur: net.Server;
  port: number;
  recu: string[];
  refuserAuth: boolean;
}

function fauxServeur(repondre: (ligne: string, ecrire: (s: string) => void, f: Faux) => void, banniere: string): Faux {
  const f: Faux = { serveur: net.createServer(), port: 0, recu: [], refuserAuth: false };
  f.serveur.on("connection", (socket) => {
    socket.write(banniere + "\r\n");
    let tampon = "";
    socket.on("data", (d) => {
      tampon += d.toString("utf8");
      let i: number;
      while ((i = tampon.indexOf("\r\n")) >= 0) {
        const ligne = tampon.slice(0, i);
        tampon = tampon.slice(i + 2);
        f.recu.push(ligne);
        repondre(ligne, (s) => socket.write(s + "\r\n"), f);
        if (/^QUIT/i.test(ligne)) socket.end();
      }
    });
    socket.on("error", () => {});
  });
  return f;
}

let etapeAuth = 0;
const smtp = fauxServeur((ligne, ecrire, f) => {
  if (/^EHLO /i.test(ligne)) {
    ecrire("250-mail.b2.exemple.invalid");
    ecrire("250-SIZE 15728640");
    ecrire("250-AUTH LOGIN PLAIN");
    ecrire("250-DSN");
    ecrire("250 8BITMIME");
  } else if (/^AUTH LOGIN/i.test(ligne)) {
    etapeAuth = 1;
    ecrire("334 VXNlcm5hbWU6");
  } else if (etapeAuth === 1) {
    etapeAuth = 2;
    ecrire("334 UGFzc3dvcmQ6");
  } else if (etapeAuth === 2) {
    etapeAuth = 0;
    ecrire(f.refuserAuth ? "535 5.7.8 Error: authentication failed" : "235 2.7.0 Authentication successful");
  } else if (/^QUIT/i.test(ligne)) {
    ecrire("221 2.0.0 Bye");
  } else {
    ecrire("502 5.5.2 Error: command not recognized");
  }
}, "220 mail.b2.exemple.invalid ESMTP");

const pop3 = fauxServeur((ligne, ecrire, f) => {
  if (/^USER /i.test(ligne)) ecrire("+OK");
  else if (/^PASS /i.test(ligne)) ecrire(f.refuserAuth ? "-ERR [AUTH] Authentication failed." : "+OK Logged in.");
  else if (/^STAT/i.test(ligne)) ecrire("+OK 3 45678");
  else if (/^QUIT/i.test(ligne)) ecrire("+OK Logging out.");
  else ecrire("-ERR Unknown command");
}, "+OK Dovecot ready.");

before(async () => {
  for (const f of [smtp, pop3]) {
    await new Promise<void>((r) => f.serveur.listen(0, "127.0.0.1", () => r()));
    f.port = (f.serveur.address() as net.AddressInfo).port;
  }
});
after(async () => {
  for (const f of [smtp, pop3]) await new Promise<void>((r) => f.serveur.close(() => r()));
});

/** Une socket Node, présentée comme une connexion Deno à ConnexionLignes. */
const ouvrirNode: OuvrirSonde = (hote, port) =>
  new Promise((resolve, reject) => {
    const socket = net.connect({ host: hote, port }, () => {
      const file: Uint8Array[] = [];
      let attente: ((v: Uint8Array | null) => void) | null = null;
      let fini = false;
      socket.on("data", (d) => {
        const o = new Uint8Array(d);
        if (attente) {
          const a = attente;
          attente = null;
          a(o);
        } else file.push(o);
      });
      socket.on("close", () => {
        fini = true;
        if (attente) {
          const a = attente;
          attente = null;
          a(null);
        }
      });
      const lireVers = async (tampon: Uint8Array): Promise<number | null> => {
        const o = file.length > 0 ? file.shift()! : fini ? null : await new Promise<Uint8Array | null>((r) => (attente = r));
        if (o === null) return null;
        const n = Math.min(o.length, tampon.length);
        tampon.set(o.subarray(0, n));
        if (n < o.length) file.unshift(o.subarray(n));
        return n;
      };
      resolve({
        read: lireVers,
        write: (o: Uint8Array) => new Promise<number>((res, rej) => socket.write(o, (e) => (e ? rej(e) : res(o.length)))),
        close: () => socket.destroy(),
      } as unknown as Deno.Conn);
    });
    socket.on("error", reject);
  });

const configuration = (portSmtp: number, portPop3: number): ConfigTransport => ({
  environnement: "GIE_VALIDATION",
  smtp: {
    host: "127.0.0.1", port: portSmtp, username: "992521013@b2.exemple.invalid", password: MOT_DE_PASSE,
    expediteur: "992521013@b2.exemple.invalid", chiffrement: "aucun",
  },
  pop3: {
    host: "127.0.0.1", port: portPop3, username: "992521013@b2.exemple.invalid", password: MOT_DE_PASSE,
    chiffrement: "aucun", supprimerApresReleve: false,
  },
  chiffrementContenu: { mode: "cms", sujetAttendu: { O: "x" }, compresser: false },
});

const INTERDITES_SMTP = /^(MAIL|RCPT|DATA|BDAT|VRFY|EXPN)\b/i;
const INTERDITES_POP3 = /^(RETR|DELE|TOP|UIDL)\b/i;

describe("La sonde SMTP", () => {
  it("joint le relais, lit ses extensions, s'authentifie, et ne dépose rien", async () => {
    smtp.recu = [];
    smtp.refuserAuth = false;
    const v = await sonderSmtp(configuration(smtp.port, pop3.port), { ouvrir: ouvrirNode });
    assert.equal(v.erreur, null, v.etapes.join(" | "));
    assert.equal(v.joignable, true);
    assert.equal(v.authentifie, true);
    assert.equal(v.dsn, true, "le relais annonce DSN : l'avis de non-remise pourra être demandé");
    assert.ok(v.capacites?.includes("AUTH"));
    assert.ok(!smtp.recu.some((l) => INTERDITES_SMTP.test(l)), `commande interdite reçue : ${smtp.recu.join(" | ")}`);
    assert.equal(smtp.recu.at(-1), "QUIT");
    assert.ok(!JSON.stringify(v).includes(MOT_DE_PASSE), "le mot de passe ne figure jamais dans le verdict");
    assert.ok(!JSON.stringify(v).includes(btoa(MOT_DE_PASSE)), "ni en clair, ni en base 64");
  });

  it("dit un refus d'authentification, et ne dépose rien non plus", async () => {
    smtp.recu = [];
    smtp.refuserAuth = true;
    const v = await sonderSmtp(configuration(smtp.port, pop3.port), { ouvrir: ouvrirNode });
    assert.equal(v.joignable, true);
    assert.equal(v.authentifie, false);
    assert.match(v.erreur ?? "", /authentification refusée/);
    assert.ok(v.etapes.some((e) => e.includes("535")));
    assert.ok(!smtp.recu.some((l) => INTERDITES_SMTP.test(l)));
  });

  it("dit qu'un relais est injoignable", async () => {
    const fermé = net.createServer();
    await new Promise<void>((r) => fermé.listen(0, "127.0.0.1", () => r()));
    const port = (fermé.address() as net.AddressInfo).port;
    await new Promise<void>((r) => fermé.close(() => r()));
    const v = await sonderSmtp(configuration(port, pop3.port), { ouvrir: ouvrirNode, delaiMs: 2000 });
    assert.equal(v.joignable, false);
    assert.ok(v.erreur);
  });
});

describe("La sonde POP3", () => {
  it("ouvre la BAL, compte ses messages, et n'en lit ni n'en retire aucun", async () => {
    pop3.recu = [];
    pop3.refuserAuth = false;
    const v = await sonderPop3(configuration(smtp.port, pop3.port), { ouvrir: ouvrirNode });
    assert.equal(v.erreur, null, v.etapes.join(" | "));
    assert.equal(v.authentifie, true);
    assert.equal(v.messagesEnAttente, 3);
    assert.ok(!pop3.recu.some((l) => INTERDITES_POP3.test(l)), `commande interdite reçue : ${pop3.recu.join(" | ")}`);
    assert.deepEqual(pop3.recu.map((l) => l.split(" ")[0]), ["USER", "PASS", "STAT", "QUIT"]);
    assert.ok(!JSON.stringify(v).includes(MOT_DE_PASSE));
  });

  it("dit un refus d'authentification, sans rien tenter d'autre", async () => {
    pop3.recu = [];
    pop3.refuserAuth = true;
    const v = await sonderPop3(configuration(smtp.port, pop3.port), { ouvrir: ouvrirNode });
    assert.equal(v.authentifie, false);
    assert.deepEqual(pop3.recu.map((l) => l.split(" ")[0]), ["USER", "PASS", "QUIT"]);
  });
});
