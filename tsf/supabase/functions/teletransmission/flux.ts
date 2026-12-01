// =============================================================================
// Lecture ligne à ligne d'une connexion, partagée par SMTP et POP3.
//
// Les deux protocoles sont des dialogues de lignes terminées par CRLF, et les
// deux ont la même mauvaise surprise : une réponse peut arriver en plusieurs
// paquets TCP, ou plusieurs réponses dans un seul. Lire « ce qui vient » sans
// tampon marche en test et casse en production.
// =============================================================================

const CRLF = "\r\n";

export class ConnexionLignes {
  #conn: Deno.Conn;
  #tampon = "";
  #decodeur = new TextDecoder();
  #encodeur = new TextEncoder();

  constructor(conn: Deno.Conn) {
    this.#conn = conn;
  }

  get conn(): Deno.Conn {
    return this.#conn;
  }

  /** Remplace la connexion sous-jacente : STARTTLS enveloppe la précédente. */
  remplacerConn(conn: Deno.Conn) {
    this.#conn = conn;
  }

  async lireLigne(): Promise<string> {
    for (;;) {
      const fin = this.#tampon.indexOf(CRLF);
      if (fin >= 0) {
        const ligne = this.#tampon.slice(0, fin);
        this.#tampon = this.#tampon.slice(fin + CRLF.length);
        return ligne;
      }
      const paquet = new Uint8Array(4096);
      const lus = await this.#conn.read(paquet);
      if (lus === null) {
        // Le pair a fermé. Ce qui reste au tampon est la dernière ligne, même
        // sans CRLF final — certains serveurs coupent court.
        const reste = this.#tampon;
        this.#tampon = "";
        if (reste === "") throw new Error("Connexion fermée par le serveur.");
        return reste;
      }
      this.#tampon += this.#decodeur.decode(paquet.subarray(0, lus));
    }
  }

  async ecrire(texte: string): Promise<void> {
    await this.#conn.write(this.#encodeur.encode(texte));
  }

  fermer(): void {
    try {
      this.#conn.close();
    } catch {
      // Fermer une connexion déjà fermée n'est pas une erreur exploitable.
    }
  }
}

export { CRLF };
