// =============================================================================
// Pop3Mailbox — relève de la boîte aux lettres de l'émetteur.
//
// CE CODE N'A JAMAIS ÉTÉ EXÉCUTÉ CONTRE LE CNDA, pour les mêmes raisons que le
// client SMTP : les coordonnées de la boîte de retour ne sont pas connues.
//
// Le volet technique § 1.2.1 nomme POP3 dans l'organisation des échanges, et
// § 1.2.2 dit que le Frontal poste les retours « vers les différentes boîtes
// aux lettres de chaque émetteur ». C'est tout ce dont ce client a besoin.
//
// IL NE CLASSE RIEN, ET NE SUPPRIME QU'À LA DEMANDE.
//
// Le tri entre message de service et RSP se fait en base, où il est éprouvé.
// Ici on relève, on rend le brut, et on ne détruit un message de la boîte que
// si la configuration l'exige — les preuves du dossier de conformité vivent
// aussi dans cette boîte.
// =============================================================================

import { ConnexionLignes, CRLF } from "./flux.ts";
import type { ConfigTransport } from "./config.ts";
import { extraireEntetes } from "./entetes.ts";
import type { MessageRecu } from "./transport.ts";

// TODO_GIE_VALIDATION — coordonnées et protocole de la boîte de retour.
//
// Le volet technique nomme POP3 dans l'organisation des échanges, mais ni le
// serveur, ni le port, ni les identifiants, ni le chiffrement attendu n'ont été
// communiqués. Le nommage des fichiers de retour n'est pas documenté non plus :
// l'heuristique de `#nomDeFichier()` est annoncée comme telle, jamais présentée
// comme une règle CNDA.

export class Pop3Mailbox {
  readonly #config: ConfigTransport;

  constructor(config: ConfigTransport) {
    this.#config = config;
  }

  get config(): ConfigTransport {
    return this.#config;
  }

  async relever(): Promise<MessageRecu[]> {
    const { host, port, chiffrement, username, password, supprimerApresReleve } =
      this.config.pop3;

    const conn = chiffrement === "tls"
      ? await Deno.connectTls({ hostname: host, port })
      : await Deno.connect({ hostname: host, port });
    const flux = new ConnexionLignes(conn);

    try {
      await this.#attendreOk(flux);

      if (chiffrement === "starttls") {
        await this.#commande(flux, "STLS");
        flux.remplacerConn(
          await Deno.startTls(flux.conn as Deno.TcpConn, { hostname: host }),
        );
      }

      await this.#commande(flux, `USER ${username}`);
      await this.#commande(flux, `PASS ${password}`);

      // UIDL rend un identifiant STABLE par message, indépendant du rang.
      // Le rang, lui, change dès qu'un message est supprimé : s'y fier ferait
      // relever deux fois le même retour ou en sauter un.
      const identifiants = await this.#uidl(flux);

      const messages: MessageRecu[] = [];
      for (const [rang, remoteId] of identifiants) {
        const brut = await this.#retr(flux, rang);
        messages.push({
          remoteId,
          filename: this.#nomDeFichier(brut, remoteId),
          rawContent: brut,
          // Sans eux, un 4000 n'est pas reconnaissable : son nom de fichier
          // ne dit rien, c'est son en-tête qui parle.
          entetes: extraireEntetes(brut),
        });
        if (supprimerApresReleve) {
          await this.#commande(flux, `DELE ${rang}`);
        }
      }

      await this.#commande(flux, "QUIT");
      return messages;
    } finally {
      flux.fermer();
    }
  }

  async #attendreOk(flux: ConnexionLignes): Promise<string> {
    const ligne = await flux.lireLigne();
    if (!ligne.startsWith("+OK")) {
      throw new Error(`Réponse POP3 négative : « ${ligne} ».`);
    }
    return ligne;
  }

  async #commande(flux: ConnexionLignes, ligne: string): Promise<string> {
    await flux.ecrire(ligne + CRLF);
    return await this.#attendreOk(flux);
  }

  /** Rend les couples (rang, identifiant stable) de la boîte. */
  async #uidl(flux: ConnexionLignes): Promise<Array<[number, string]>> {
    await this.#commande(flux, "UIDL");
    const couples: Array<[number, string]> = [];
    for (;;) {
      const ligne = await flux.lireLigne();
      if (ligne === ".") break;
      const [rang, id] = ligne.split(/\s+/, 2);
      const n = Number.parseInt(rang, 10);
      if (Number.isInteger(n) && id) couples.push([n, id]);
    }
    return couples;
  }

  /**
   * Récupère un message entier.
   *
   * Le « byte-stuffing » de POP3 double le point en tête de ligne, exactement
   * comme SMTP. Ne pas le défaire abîmerait un fichier B2 dont une ligne
   * commencerait par un point — improbable, mais un fichier abîmé se voit deux
   * jours plus tard, en message de service.
   */
  async #retr(flux: ConnexionLignes, rang: number): Promise<string> {
    await this.#commande(flux, `RETR ${rang}`);
    const lignes: string[] = [];
    for (;;) {
      const ligne = await flux.lireLigne();
      if (ligne === ".") break;
      lignes.push(ligne.startsWith("..") ? ligne.slice(1) : ligne);
    }
    return lignes.join("\n");
  }

  /**
   * Un nom de fichier exploitable, tiré du message.
   *
   * Il sert au classement heuristique côté base — `classify_return_file()` y
   * cherche une référence 2111, 531 ou 900. Quand le message n'en porte aucun,
   * l'identifiant distant fait l'affaire : mieux vaut un nom inutile qu'un nom
   * inventé qui ferait classer à tort.
   */
  #nomDeFichier(brut: string, remoteId: string): string {
    const piece = brut.match(/filename="?([^"\r\n;]+)"?/i);
    if (piece?.[1]) return piece[1].trim();
    const sujet = brut.match(/^Subject:\s*(.+)$/im);
    if (sujet?.[1]) return sujet[1].trim();
    return remoteId;
  }
}
