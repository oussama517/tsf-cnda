// =============================================================================
// La sonde de transport — joindre le relais SMTP et la BAL de retour, SANS RIEN
// ENVOYER NI RIEN RETIRER.
//
// POURQUOI
//
// Le transport retenu est auto-hébergé : TSF → Postfix HK INVEST (465, TLS
// implicite, authentifié) → MX du RSV ; retours → BAL technique HK INVEST,
// relevée en POP3S (995). Avant le premier flux, il faut savoir que la fonction
// — là où elle tourne, Supabase Edge ou serveur — joint ces deux services avec
// SES paramètres, et s'y authentifie. Aucun outil en ligne de commande lancé
// ailleurs ne prouve cela.
//
// CE QUE LA SONDE FAIT, ET CE QU'ELLE NE FAIT JAMAIS
//
//   SMTP : connexion, bannière 220, EHLO, STARTTLS s'il est configuré, AUTH
//          LOGIN, QUIT. JAMAIS de MAIL FROM, de RCPT TO ni de DATA : aucun
//          message ne peut naître d'une sonde.
//   POP3 : connexion, bannière, STLS s'il est configuré, USER, PASS, STAT,
//          QUIT. JAMAIS de RETR, de DELE ni de UIDL : la boîte reste intacte.
//
// Le mot de passe traverse la connexion, jamais le verdict : les étapes
// consignées disent « mot de passe envoyé », pas lequel.
//
// Module à part : le chemin d'envoi (`smtp.ts`) et la relève (`pop3.ts`) n'en
// dépendent pas, et n'ont pas changé.
// =============================================================================

import type { ConfigTransport } from "./config.ts";
import { ConnexionLignes, CRLF } from "./flux.ts";

/** Ouvre une connexion, en clair ou en TLS implicite. Injectée par les tests. */
export type OuvrirSonde = (hote: string, port: number, tls: boolean) => Promise<Deno.Conn>;
/** Passe une connexion en TLS (STARTTLS, STLS). */
export type ChiffrerSonde = (conn: Deno.Conn, hote: string) => Promise<Deno.Conn>;

export const ouvrirDeno: OuvrirSonde = (hote, port, tls) =>
  tls ? Deno.connectTls({ hostname: hote, port }) : Deno.connect({ hostname: hote, port });

export const chiffrerDeno: ChiffrerSonde = (conn, hote) =>
  Deno.startTls(conn as Deno.TcpConn, { hostname: hote });

export interface OptionsSonde {
  readonly ouvrir?: OuvrirSonde;
  readonly chiffrer?: ChiffrerSonde;
  /** Délai total par service. 20 s par défaut. */
  readonly delaiMs?: number;
}

export interface VerdictSonde {
  readonly service: "smtp" | "pop3";
  readonly hote: string;
  readonly port: number;
  readonly chiffrement: string;
  readonly joignable: boolean;
  readonly authentifie: boolean;
  /** Ce qui a été échangé, sans aucun secret. */
  readonly etapes: string[];
  /** SMTP : les extensions annoncées au dernier EHLO. */
  readonly capacites?: string[];
  /** SMTP : l'extension DSN est-elle annoncée ? ETS-DT-001 § 4.1.6 demande l'avis de non-remise. */
  readonly dsn?: boolean;
  /** POP3 : le nombre de messages en attente, lu par STAT. */
  readonly messagesEnAttente?: number | null;
  readonly erreur: string | null;
}

const b64 = (s: string) => btoa(String.fromCharCode(...new TextEncoder().encode(s)));

/** Lit une réponse SMTP entière — « 250-… » jusqu'à « 250 … ». */
async function reponseSmtp(flux: ConnexionLignes): Promise<{ code: number; lignes: string[] }> {
  const lignes: string[] = [];
  for (;;) {
    const ligne = await flux.lireLigne();
    lignes.push(ligne);
    if (!/^\d{3}-/.test(ligne)) return { code: Number.parseInt(ligne.slice(0, 3), 10), lignes };
  }
}

async function avecDelai<T>(delaiMs: number, fermer: () => void, travail: Promise<T>): Promise<T> {
  let minuterie: ReturnType<typeof setTimeout> | undefined;
  const expiration = new Promise<never>((_, rejeter) => {
    minuterie = setTimeout(() => {
      fermer();
      rejeter(new Error(`aucune réponse en ${delaiMs} ms`));
    }, delaiMs);
  });
  travail.catch(() => {});
  try {
    return await Promise.race([travail, expiration]);
  } finally {
    clearTimeout(minuterie);
  }
}

// --- SMTP --------------------------------------------------------------------

export async function sonderSmtp(config: ConfigTransport, options: OptionsSonde = {}): Promise<VerdictSonde> {
  const { host, port, username, password, expediteur, chiffrement } = config.smtp;
  const ouvrir = options.ouvrir ?? ouvrirDeno;
  const chiffrer = options.chiffrer ?? chiffrerDeno;
  const etapes: string[] = [];
  let capacites: string[] = [];
  let joignable = false;
  let authentifie = false;
  const porteur: { flux: ConnexionLignes | null } = { flux: null };

  const dialogue = async (): Promise<void> => {
    const flux = new ConnexionLignes(await ouvrir(host, port, chiffrement === "tls"));
    porteur.flux = flux;
    joignable = true;
    etapes.push(`connexion ${host}:${port}${chiffrement === "tls" ? " (TLS implicite)" : ""}`);

    const banniere = await reponseSmtp(flux);
    etapes.push(`bannière : ${banniere.lignes[0]}`);
    if (banniere.code !== 220) throw new Error(`bannière inattendue : ${banniere.lignes[0]}`);

    const ehlo = async () => {
      await flux.ecrire(`EHLO ${expediteur.split("@")[1] ?? "localhost"}${CRLF}`);
      const r = await reponseSmtp(flux);
      if (r.code !== 250) throw new Error(`EHLO refusé : ${r.lignes.at(-1)}`);
      capacites = r.lignes.slice(1).map((l) => l.slice(4).split(" ")[0].toUpperCase());
      etapes.push(`EHLO : ${capacites.join(", ") || "aucune extension"}`);
    };
    await ehlo();

    if (chiffrement === "starttls") {
      await flux.ecrire(`STARTTLS${CRLF}`);
      const r = await reponseSmtp(flux);
      if (r.code !== 220) throw new Error(`STARTTLS refusé : ${r.lignes.at(-1)}`);
      flux.remplacerConn(await chiffrer(flux.conn, host));
      etapes.push("STARTTLS : canal chiffré");
      await ehlo();
    }

    await flux.ecrire(`AUTH LOGIN${CRLF}`);
    let r = await reponseSmtp(flux);
    if (r.code === 334) {
      await flux.ecrire(`${b64(username)}${CRLF}`);
      r = await reponseSmtp(flux);
      if (r.code === 334) {
        await flux.ecrire(`${b64(password)}${CRLF}`);
        r = await reponseSmtp(flux);
      }
    }
    authentifie = r.code === 235;
    etapes.push(authentifie
      ? "AUTH LOGIN : identifiant et mot de passe acceptés (non consignés)"
      : `AUTH LOGIN : refusé (${r.lignes.at(-1)})`);

    // Et l'on s'arrête là. Aucun MAIL FROM : rien ne peut partir.
    await flux.ecrire(`QUIT${CRLF}`);
    const fin = await reponseSmtp(flux).catch(() => null);
    etapes.push(`QUIT${fin ? ` : ${fin.lignes[0]}` : ""}`);
    if (!authentifie) throw new Error("authentification refusée par le relais");
  };

  let erreur: string | null = null;
  try {
    await avecDelai(options.delaiMs ?? 20_000, () => porteur.flux?.fermer(), dialogue());
  } catch (e) {
    erreur = e instanceof Error ? e.message : String(e);
  } finally {
    porteur.flux?.fermer();
  }
  return {
    service: "smtp",
    hote: host,
    port,
    chiffrement,
    joignable,
    authentifie,
    etapes,
    capacites,
    dsn: capacites.includes("DSN"),
    erreur,
  };
}

// --- POP3 --------------------------------------------------------------------

export async function sonderPop3(config: ConfigTransport, options: OptionsSonde = {}): Promise<VerdictSonde> {
  const { host, port, username, password, chiffrement } = config.pop3;
  const ouvrir = options.ouvrir ?? ouvrirDeno;
  const chiffrer = options.chiffrer ?? chiffrerDeno;
  const etapes: string[] = [];
  let joignable = false;
  let authentifie = false;
  let messagesEnAttente: number | null = null;
  const porteur: { flux: ConnexionLignes | null } = { flux: null };

  const commande = async (flux: ConnexionLignes, ligne: string): Promise<string> => {
    await flux.ecrire(ligne + CRLF);
    return await flux.lireLigne();
  };

  const dialogue = async (): Promise<void> => {
    const flux = new ConnexionLignes(await ouvrir(host, port, chiffrement === "tls"));
    porteur.flux = flux;
    joignable = true;
    etapes.push(`connexion ${host}:${port}${chiffrement === "tls" ? " (TLS implicite)" : ""}`);

    const banniere = await flux.lireLigne();
    etapes.push(`bannière : ${banniere}`);
    if (!banniere.startsWith("+OK")) throw new Error(`bannière inattendue : ${banniere}`);

    if (chiffrement === "starttls") {
      const r = await commande(flux, "STLS");
      if (!r.startsWith("+OK")) throw new Error(`STLS refusé : ${r}`);
      flux.remplacerConn(await chiffrer(flux.conn, host));
      etapes.push("STLS : canal chiffré");
    }

    const u = await commande(flux, `USER ${username}`);
    const p = u.startsWith("+OK") ? await commande(flux, `PASS ${password}`) : u;
    authentifie = p.startsWith("+OK");
    etapes.push(authentifie ? "USER / PASS : acceptés (non consignés)" : `USER / PASS : refusés (${p})`);

    if (authentifie) {
      // STAT compte, sans rien lire ni rien retirer.
      const stat = await commande(flux, "STAT");
      const trouve = stat.match(/^\+OK\s+(\d+)/);
      messagesEnAttente = trouve ? Number.parseInt(trouve[1], 10) : null;
      etapes.push(`STAT : ${stat}`);
    }

    const fin = await commande(flux, "QUIT").catch(() => "");
    etapes.push(`QUIT${fin ? ` : ${fin}` : ""}`);
    if (!authentifie) throw new Error("authentification refusée par la BAL");
  };

  let erreur: string | null = null;
  try {
    await avecDelai(options.delaiMs ?? 20_000, () => porteur.flux?.fermer(), dialogue());
  } catch (e) {
    erreur = e instanceof Error ? e.message : String(e);
  } finally {
    porteur.flux?.fermer();
  }
  return {
    service: "pop3",
    hote: host,
    port,
    chiffrement,
    joignable,
    authentifie,
    etapes,
    messagesEnAttente,
    erreur,
  };
}
