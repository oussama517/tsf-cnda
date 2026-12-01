// =============================================================================
// Les en-têtes d'un message relevé — ce par quoi un message de service se
// reconnaît.
//
// ETS-DT-001 § 5.2.2 :
//
//   RG_PR600  le type de message se lit dans le 1er sous-champ de
//             « Content-Description » : « SERVICE » pour un message de service ;
//   RG_PR601  « In-Reply-To » contient le SUJET du message aller ;
//   RG_PR602  le code rejet est le 4e sous-champ du « Subject » — 4000 pour un
//             flux chiffré en erreur.
//
// La relève ne rendait que le brut et un nom de fichier. Le classement, en
// base, ne voyait donc jamais ces trois en-têtes : un 4000 entrait en
// « inconnu ». Les tests 6.9.1.2 et 6.9.1.4 de VALID-PTV-001, qui le
// provoquent volontairement, ne pouvaient pas se boucler.
//
// DEUX STRUCTURES
//
// L'annexe A3-2 en admet deux. En « single part », « Content-Description » est
// un en-tête du message. En « multipart/mixed », c'est un en-tête de la
// première partie, et le message ne porte que « Content-Type: multipart/… ».
// Les deux se lisent ici ; le « Content-Type » rendu reste celui du message,
// parce que c'est lui qui distingue un avis d'acheminement (RFC 3462).
//
// ON NE CLASSE RIEN
//
// On rend les en-têtes ; `classify_return_file()` classe, en base, où la règle
// est éprouvée. Et le brut reste conservé tel quel à côté.
// =============================================================================

/**
 * Les en-têtes retenus, sous leur graphie canonique — celle que lit la base.
 *
 * Une liste fermée plutôt que tout l'en-tête : les « Received » d'un relais
 * n'apprennent rien au classement, et le brut les garde de toute façon.
 */
const RETENUS = [
  "Date",
  "From",
  "To",
  "Subject",
  "In-Reply-To",
  "Message-ID",
  "MIME-Version",
  "Content-Type",
  "Content-Transfer-Encoding",
  "Content-Description",
  "X-SV_CHIFFREMENT",
] as const;

const CANONIQUE = new Map<string, string>(RETENUS.map((nom) => [nom.toLowerCase(), nom]));

export type EntetesRetour = Readonly<Record<string, string>>;

/**
 * Lit un bloc d'en-têtes à partir de la ligne `debut`, jusqu'à la première
 * ligne vide. Rend les champs, en minuscules, et l'indice de cette ligne vide.
 */
function lireBloc(lignes: readonly string[], debut: number): { champs: Map<string, string>; fin: number } {
  const champs = new Map<string, string>();
  let courant = "";
  let i = debut;
  for (; i < lignes.length; i++) {
    const ligne = lignes[i];
    if (ligne === "") break;

    // RFC 5322 § 2.2.3 : une ligne qui commence par un blanc prolonge le champ
    // précédent. Un sujet plié par un relais reste un seul sujet.
    if (/^[ \t]/.test(ligne)) {
      if (courant) champs.set(courant, `${champs.get(courant)} ${ligne.trim()}`);
      continue;
    }

    const deuxPoints = ligne.indexOf(":");
    if (deuxPoints <= 0) {
      courant = "";
      continue;
    }
    const nom = ligne.slice(0, deuxPoints).trim().toLowerCase();
    // Le premier l'emporte. Un second « Subject » n'est pas une correction du
    // premier ; ses lignes de continuation sont ignorées avec lui.
    if (champs.has(nom)) {
      courant = "";
      continue;
    }
    champs.set(nom, ligne.slice(deuxPoints + 1).trim());
    courant = nom;
  }
  return { champs, fin: i };
}

/** Le délimiteur d'un « multipart », guillemets ôtés. */
function delimiteur(contentType: string): string | null {
  const trouve = contentType.match(/boundary\s*=\s*(?:"([^"]+)"|([^;\s]+))/i);
  return trouve ? (trouve[1] ?? trouve[2]) : null;
}

/**
 * « In-Reply-To » porte le sujet aller (RG_PR601), et l'exemple de l'annexe
 * A3-2 l'écrit nu. Un relais qui l'aurait encadré de chevrons, à la manière
 * d'un Message-ID, ne doit pas faire manquer le rattachement : un sujet ne
 * commence jamais par « < ».
 */
function sujetCite(valeur: string): string {
  const v = valeur.trim();
  return v.startsWith("<") && v.endsWith(">") ? v.slice(1, -1).trim() : v;
}

/**
 * Extrait d'un message brut les en-têtes qui servent au classement.
 *
 * Ne lève jamais : un message illisible rend un objet vide, et le brut est
 * enregistré quand même — c'est lui la pièce du dossier.
 */
export function extraireEntetes(brut: string): EntetesRetour {
  const lignes = brut.split(/\r?\n/);
  const { champs, fin } = lireBloc(lignes, 0);

  // Multipart : la description de contenu est un en-tête de la première
  // partie (annexe A3-2, cas 1).
  if (!champs.has("content-description")) {
    const limite = delimiteur(champs.get("content-type") ?? "");
    if (limite) {
      const ouverture = lignes.findIndex((l, i) => i > fin && l.trimEnd() === `--${limite}`);
      if (ouverture >= 0) {
        const partie = lireBloc(lignes, ouverture + 1).champs;
        const description = partie.get("content-description");
        if (description !== undefined) champs.set("content-description", description);
      }
    }
  }

  const entetes: Record<string, string> = {};
  for (const [nom, valeur] of champs) {
    const canonique = CANONIQUE.get(nom);
    if (canonique) entetes[canonique] = canonique === "In-Reply-To" ? sujetCite(valeur) : valeur;
  }
  return entetes;
}
