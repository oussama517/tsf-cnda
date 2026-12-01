// =============================================================================
// XML — le strict nécessaire pour écrire une requête PEC+ et relire sa réponse.
//
// POURQUOI CE FICHIER EST UNE COPIE, ET POURQUOI C'EST VOULU
//
// Le module SEFi possède un fichier identique. Importer le sien depuis ici
// créerait une dépendance entre deux modules qui doivent rester séparés : le
// jour où SEFi évolue pour un besoin qui lui est propre, PEC+ changerait de
// comportement sans que personne l'ait demandé, et le CNDA a vérifié PEC+ dans
// un état précis.
//
// La duplication est donc le choix, pas l'accident. Chaque module a sa propre
// suite de tests sur son propre fichier.
//
// CE QUE CE MODULE N'EST PAS
//
// Un analyseur XML général. Il ne connaît ni DTD, ni entités personnalisées, ni
// instructions de traitement autres que le prologue. Il refuse ce qu'il ne sait
// pas lire plutôt que de le deviner.
// =============================================================================

// --- Écriture ---------------------------------------------------------------

/**
 * Échappe le texte d'un nœud.
 *
 * Les cinq caractères réservés y passent, y compris l'apostrophe et le
 * guillemet : le même échappement sert pour le contenu et pour les valeurs
 * d'attribut, et une raison sociale porte des apostrophes plus souvent qu'on
 * ne le croit.
 */
export function echapper(texte: string): string {
  return texte
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

export type Attributs = Readonly<Record<string, string | undefined>>;

/** Un élément complet. `contenu` vaut null pour une balise auto-fermante. */
export function element(
  nom: string,
  attributs: Attributs = {},
  contenu: string | null = null,
): string {
  const attrs = Object.entries(attributs)
    .filter(([, v]) => v !== undefined)
    .map(([k, v]) => ` ${k}="${echapper(String(v))}"`)
    .join("");
  if (contenu === null) return `<${nom}${attrs}/>`;
  return `<${nom}${attrs}>${contenu}</${nom}>`;
}

/** Un élément dont le contenu est du texte, échappé. */
export function texte(nom: string, valeur: string, attributs: Attributs = {}): string {
  return element(nom, attributs, echapper(valeur));
}

/**
 * Un élément optionnel : rend la chaîne vide quand la valeur est absente.
 *
 * Les XSD du package emploient `minOccurs="0"` en abondance. Une balise vide
 * n'est PAS équivalente à une balise absente : `<Nom></Nom>` déclare un nom
 * vide, l'absence déclare qu'on ne le connaît pas.
 */
export function optionnel(
  nom: string,
  valeur: string | null | undefined,
  attributs: Attributs = {},
): string {
  if (valeur === null || valeur === undefined || valeur === "") return "";
  return texte(nom, valeur, attributs);
}

export function sequence(...morceaux: (string | null | undefined)[]): string {
  return morceaux.filter((m): m is string => Boolean(m)).join("");
}

/** Le prologue, puis le document. Encodage UTF-8, jamais autre chose. */
export function document(racine: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?>${racine}`;
}

// --- Lecture ----------------------------------------------------------------

export interface Noeud {
  /** Le nom tel qu'il figure dans la source, préfixe compris. */
  readonly nom: string;
  /** Le nom sans préfixe de espace de noms. C'est par lui qu'on cherche. */
  readonly local: string;
  readonly attributs: Readonly<Record<string, string>>;
  readonly enfants: Noeud[];
  /** Le texte propre au nœud, hors texte de ses enfants. */
  readonly texte: string;
}

function desechapper(brut: string): string {
  return brut
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&#x([0-9a-fA-F]+);/g, (_, n) => String.fromCodePoint(Number.parseInt(n, 16)))
    // L'esperluette en dernier : la dénouer d'abord ressusciterait les autres
    // entités à partir d'un texte qui contenait littéralement « &lt; ».
    .replace(/&amp;/g, "&");
}

function lireAttributs(brut: string): Record<string, string> {
  const attributs: Record<string, string> = {};
  for (const m of brut.matchAll(/([\w:.-]+)\s*=\s*"([^"]*)"|([\w:.-]+)\s*=\s*'([^']*)'/g)) {
    const nom = m[1] ?? m[3];
    const valeur = m[2] ?? m[4] ?? "";
    attributs[nom] = desechapper(valeur);
  }
  return attributs;
}

const NOM_LOCAL = (nom: string) => {
  const i = nom.indexOf(":");
  return i === -1 ? nom : nom.slice(i + 1);
};

/**
 * Analyse un document et rend sa racine.
 *
 * Refuse un document mal fermé plutôt que de rendre un arbre partiel : une
 * réponse tronquée doit se voir, pas se lire à moitié.
 */
export function lireDocument(source: string): Noeud {
  // Le prologue et les commentaires ne portent rien qui nous concerne.
  const xml = source
    .replace(/<\?xml[\s\S]*?\?>/g, "")
    .replace(/<!--[\s\S]*?-->/g, "");

  const pile: Noeud[] = [];
  let racine: Noeud | null = null;
  const motif = /<\/?([\w:.-]+)((?:\s+[\w:.-]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*(\/?)>|<!\[CDATA\[([\s\S]*?)\]\]>/g;

  let position = 0;
  let m: RegExpExecArray | null;
  while ((m = motif.exec(xml)) !== null) {
    // Le texte qui précède la balise appartient au nœud courant.
    const avant = xml.slice(position, m.index);
    if (pile.length > 0 && avant.trim() !== "") {
      const courant = pile[pile.length - 1] as { texte: string };
      courant.texte += desechapper(avant);
    }
    position = m.index + m[0].length;

    if (m[4] !== undefined) {
      // CDATA : le contenu part tel quel, sans déséchappement.
      if (pile.length > 0) (pile[pile.length - 1] as { texte: string }).texte += m[4];
      continue;
    }

    const fermante = m[0].startsWith("</");
    const nom = m[1];

    if (fermante) {
      const ferme = pile.pop();
      if (!ferme || ferme.nom !== nom) {
        throw new Error(
          `XML mal formé : </${nom}> ferme ${ferme ? `<${ferme.nom}>` : "rien"}.`,
        );
      }
      if (pile.length === 0) racine = ferme;
      continue;
    }

    const noeud: Noeud = {
      nom,
      local: NOM_LOCAL(nom),
      attributs: lireAttributs(m[2] ?? ""),
      enfants: [],
      texte: "",
    };
    if (pile.length > 0) pile[pile.length - 1].enfants.push(noeud);

    if (m[3] === "/") {
      // Auto-fermante : elle ne devient jamais le nœud courant.
      if (pile.length === 0) racine = noeud;
    } else {
      pile.push(noeud);
    }
  }

  if (pile.length > 0) {
    throw new Error(`XML mal formé : <${pile[pile.length - 1].nom}> n'est jamais fermé.`);
  }
  if (!racine) throw new Error("XML vide : aucun élément racine.");
  return racine;
}

/**
 * Les nœuds qui répondent à un chemin de noms LOCAUX, séparés par « / ».
 *
 * On cherche par nom local et non par nom qualifié : les espaces de noms des
 * réponses SEFi sont fixés par les XSD, mais leurs PRÉFIXES sont au choix de
 * l'émetteur. Chercher `facturation:CLAUSE` marcherait aujourd'hui et casserait
 * le jour où le serveur préfixe autrement.
 */
export function tous(depuis: Noeud, chemin: string): Noeud[] {
  const etapes = chemin.split("/").filter((e) => e !== "");
  let niveau: Noeud[] = [depuis];
  for (const etape of etapes) {
    niveau = niveau.flatMap((n) => n.enfants.filter((e) => e.local === etape));
  }
  return niveau;
}

/** Le premier nœud du chemin, ou null. */
export function premier(depuis: Noeud, chemin: string): Noeud | null {
  return tous(depuis, chemin)[0] ?? null;
}

/** Le texte du premier nœud du chemin, ou null s'il n'existe pas. */
export function valeur(depuis: Noeud, chemin: string): string | null {
  const n = premier(depuis, chemin);
  return n ? n.texte.trim() : null;
}

/**
 * Le premier nœud portant ce nom local, à n'importe quelle profondeur.
 *
 * Utile pour le corps SOAP, dont la profondeur exacte dépend des en-têtes
 * présents : chercher `Body` puis descendre est plus robuste qu'un chemin figé.
 */
export function trouver(depuis: Noeud, local: string): Noeud | null {
  if (depuis.local === local) return depuis;
  for (const enfant of depuis.enfants) {
    const trouve = trouver(enfant, local);
    if (trouve) return trouve;
  }
  return null;
}
