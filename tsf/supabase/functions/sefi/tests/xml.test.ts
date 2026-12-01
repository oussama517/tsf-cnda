// =============================================================================
// L'écrivain et le lecteur XML.
//
// Ce module ne sert à rien s'il est presque juste : un caractère mal échappé
// dans une raison sociale, et le message entier devient invalide.
// =============================================================================

import { strict as assert } from "node:assert";
import { describe, it } from "node:test";

import {
  document,
  echapper,
  element,
  lireDocument,
  optionnel,
  premier,
  sequence,
  texte,
  tous,
  trouver,
  valeur,
} from "../xml.ts";

describe("Écriture", () => {
  it("échappe les cinq caractères réservés", () => {
    assert.equal(
      echapper(`Taxis "Bel & Bon" <de l'Isère>`),
      "Taxis &quot;Bel &amp; Bon&quot; &lt;de l&apos;Isère&gt;",
    );
  });

  it("échappe le texte d'un élément", () => {
    assert.equal(texte("Nom", "Bel & Bon"), "<Nom>Bel &amp; Bon</Nom>");
  });

  it("échappe aussi les valeurs d'attribut", () => {
    assert.equal(element("N", { R: 'a"b' }, "x"), '<N R="a&quot;b">x</N>');
  });

  it("rend une balise auto-fermante quand le contenu est absent", () => {
    assert.equal(element("Vide"), "<Vide/>");
  });

  it("omet un attribut indéfini plutôt que d'écrire « undefined »", () => {
    assert.equal(element("N", { A: undefined, B: "1" }, "x"), '<N B="1">x</N>');
  });

  it("distingue une balise vide d'une balise absente", () => {
    // Une balise vide déclare une valeur vide ; l'absence déclare qu'on ne la
    // connaît pas. Les XSD du package emploient minOccurs="0" partout.
    assert.equal(optionnel("Nom", ""), "");
    assert.equal(optionnel("Nom", null), "");
    assert.equal(optionnel("Nom", undefined), "");
    assert.equal(optionnel("Nom", "X"), "<Nom>X</Nom>");
  });

  it("assemble une séquence en ignorant les morceaux vides", () => {
    assert.equal(sequence("<a/>", "", null, undefined, "<b/>"), "<a/><b/>");
  });

  it("préfixe le document de son prologue", () => {
    assert.match(document("<a/>"), /^<\?xml version="1\.0" encoding="UTF-8"\?><a\/>$/);
  });
});

describe("Lecture", () => {
  const source = `<?xml version="1.0"?>
    <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope">
      <soap:Body>
        <f:FACTURE xmlns:f="urn:x">
          <f:CLAUSE><f:Texte>Je certifie &amp; j'atteste</f:Texte></f:CLAUSE>
          <f:DIAGNOSTIC><f:Code>A1</f:Code><f:Libelle>Un</f:Libelle></f:DIAGNOSTIC>
          <f:DIAGNOSTIC><f:Code>A2</f:Code><f:Libelle>Deux</f:Libelle></f:DIAGNOSTIC>
        </f:FACTURE>
      </soap:Body>
    </soap:Envelope>`;

  it("cherche par nom local, sans dépendre du préfixe", () => {
    // Les espaces de noms sont fixés par les XSD ; leurs PRÉFIXES sont au choix
    // de l'émetteur. Un chemin qui contiendrait « f: » casserait le jour où le
    // serveur préfixe autrement.
    const racine = lireDocument(source);
    const facture = trouver(racine, "FACTURE");
    assert.ok(facture);
    assert.equal(valeur(facture, "CLAUSE/Texte"), "Je certifie & j'atteste");
  });

  it("rend toutes les occurrences d'un chemin répété", () => {
    const facture = trouver(lireDocument(source), "FACTURE");
    const diagnostics = tous(facture!, "DIAGNOSTIC");
    assert.equal(diagnostics.length, 2);
    assert.deepEqual(
      diagnostics.map((d) => valeur(d, "Code")),
      ["A1", "A2"],
    );
  });

  it("rend null pour un chemin absent, et non une chaîne vide", () => {
    const facture = trouver(lireDocument(source), "FACTURE");
    assert.equal(valeur(facture!, "CERTIFICAT/Valeur"), null);
    assert.equal(premier(facture!, "CERTIFICAT"), null);
  });

  it("dénoue les entités, l'esperluette en dernier", () => {
    // « &amp;lt; » doit rendre « &lt; » et non « < » : dénouer l'esperluette en
    // premier ressusciterait une entité qui n'en était pas une.
    const n = lireDocument("<a>&amp;lt;</a>");
    assert.equal(n.texte, "&lt;");
  });

  it("lit une section CDATA sans la déséchapper", () => {
    const n = lireDocument("<a><![CDATA[<pas&une balise>]]></a>");
    assert.equal(n.texte, "<pas&une balise>");
  });

  it("lit les attributs, guillemets simples compris", () => {
    const n = lireDocument(`<a b="1" c='2'/>`);
    assert.equal(n.attributs.b, "1");
    assert.equal(n.attributs.c, "2");
  });

  it("refuse un document mal fermé plutôt que de rendre un arbre partiel", () => {
    // Une réponse tronquée doit se voir. La lire à moitié produirait une
    // recevabilité fausse.
    assert.throws(() => lireDocument("<a><b></a>"), /mal formé/);
    assert.throws(() => lireDocument("<a><b/>"), /jamais fermé/);
  });

  it("refuse un document vide", () => {
    assert.throws(() => lireDocument("   "), /vide/);
  });

  it("relit ce qu'il a écrit", () => {
    const ecrit = document(
      element("Racine", {}, sequence(texte("Nom", `L'Isère & "Co"`), element("Vide"))),
    );
    const racine = lireDocument(ecrit);
    assert.equal(valeur(racine, "Nom"), `L'Isère & "Co"`);
    assert.ok(premier(racine, "Vide"));
  });
});
