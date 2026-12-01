#!/usr/bin/env python3
"""Complète le plan de tests CNDA (Rev6) pour le redépôt qui suit le CR du 30/11/2026.

    python3 -I completer_plan_30-11.py --plan <Plan_de_tests_Rev6.xlsx> --table cas_lots.csv \
        --sortie <plan_complete.xlsx> [--partiel]

Le plan est modifié DIRECTEMENT dans son XML : logo, tableaux, liens et mise en forme du classeur sont
conservés tels quels (une réécriture par une bibliothèque de tableur les perdrait). Les lignes masquées
(cas déjà validés) ne sont jamais touchées.

Les lignes VISIBLES dont « N° Facture » est vide sont celles à compléter. Pour chacune, la table fournit :
    cas,facture,lot,date_envoi[,remarque]
  · facture      : F-2026-NNN
  · lot          : LOT-2026-NNN   (l'ID fichier B2, T0 positions 50-55, est le numéro du lot)
  · date_envoi   : AAAA-MM-JJ ou JJ/MM/AAAA (date d'envoi du flux, en UTC comme les lignes déjà renseignées)
  · remarque     : facultatif, colonne « Remarques Editeur » (laissée vide si absente)
« N° Facturation » est rempli avec 992508762 s'il est vide.

Sans --partiel, une ligne visible sans entrée complète dans la table fait échouer le script (aucune sortie).
Avec --partiel, les lignes complètes sont remplies et les autres sont listées.
"""
import argparse
import csv
import re
import sys
import zipfile
from datetime import datetime
from xml.sax.saxutils import escape

FEUILLE = "xl/worksheets/sheet4.xml"          # « NOUVELLE CONVENTION TAXIS »
NUMERO_FACTURATION = "992508762"


def cas_norm(cas):
    """« 05 » et « 5 » désignent le même cas : le plan numérote sans zéro initial."""
    return re.sub(r"^0+(?=\d)", "", cas.strip())


def date_fr(texte):
    texte = texte.strip()
    for fmt in ("%Y-%m-%d", "%d/%m/%Y"):
        try:
            return datetime.strptime(texte, fmt).strftime("%d/%m/%Y")
        except ValueError:
            pass
    raise SystemExit(f"date d'envoi illisible : « {texte} » (AAAA-MM-JJ ou JJ/MM/AAAA)")


def chaines_partagees(z):
    xml = z.read("xl/sharedStrings.xml").decode("utf-8")
    return [re.sub(r"<[^>]+>", "", s) for s in re.findall(r"<si>(.*?)</si>", xml, re.S)]


def poser(ligne_xml, colonne, numero, valeur):
    """Écrit `valeur` (texte) dans la cellule vide <c r="D27" s=".."/> en conservant son style."""
    motif = re.compile(r'<c r="%s%d"((?: s="\d+")?)\s*/>' % (colonne, numero))
    nouveau, n = motif.subn(
        lambda m: f'<c r="{colonne}{numero}"{m.group(1)} t="inlineStr"><is><t>{escape(valeur)}</t></is></c>',
        ligne_xml)
    if n != 1:
        raise SystemExit(f"cellule {colonne}{numero} introuvable ou déjà renseignée")
    return nouveau


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--plan", required=True)
    ap.add_argument("--table", required=True)
    ap.add_argument("--sortie", required=True)
    ap.add_argument("--partiel", action="store_true")
    a = ap.parse_args()

    with open(a.table, encoding="utf-8", newline="") as f:
        table = {cas_norm(r["cas"]): {k: (v or "").strip() for k, v in r.items()} for r in csv.DictReader(f)}

    with zipfile.ZipFile(a.plan) as z:
        partagees = chaines_partagees(z)
        feuille = z.read(FEUILLE).decode("utf-8")

        a_remplir, deja = [], []
        for m in re.finditer(r'<row r="(\d+)"([^>]*)>(.*?)</row>', feuille, re.S):
            numero, attrs, corps = int(m.group(1)), m.group(2), m.group(3)
            if numero < 5 or 'hidden="1"' in attrs:
                continue
            cellule_a = re.search(r'<c r="A%d"([^>]*)>(?:<v>(.*?)</v>)?' % numero, corps)
            if not cellule_a or cellule_a.group(2) is None:
                continue
            cas = partagees[int(cellule_a.group(2))] if 't="s"' in cellule_a.group(1) else cellule_a.group(2)
            if re.search(r'<c r="D%d"[^>]*/>' % numero, corps):     # N° Facture vide
                a_remplir.append((numero, cas_norm(cas)))
            else:
                deja.append(cas_norm(cas))

        manque, remplis = [], []
        for numero, cas in a_remplir:
            e = table.get(cas)
            if not e or not (e.get("facture") and e.get("lot") and e.get("date_envoi")):
                manque.append(cas)
                continue
            if not re.fullmatch(r"F-\d{4}-\d{3}", e["facture"]) or not re.fullmatch(r"LOT-\d{4}-\d{3}", e["lot"]):
                raise SystemExit(f"cas {cas} : facture « {e['facture']} » ou lot « {e['lot']} » mal formé")
            remplis.append((numero, cas, e))
        en_trop = [c for c in table if c not in {c for _, c in a_remplir}]
        if en_trop:
            raise SystemExit(f"cas de la table sans ligne vide visible dans le plan : {', '.join(en_trop)}")
        if manque and not a.partiel:
            raise SystemExit("lignes à compléter sans données : " + ", ".join(manque) + "  (--partiel pour continuer)")
        lots = [e["lot"] for _, _, e in remplis]
        if len(set(lots)) != len(lots):
            raise SystemExit("un même lot est attribué à plusieurs cas")

        for numero, cas, e in remplis:
            m = re.search(r'<row r="%d"[^>]*>.*?</row>' % numero, feuille, re.S)
            ligne = m.group(0)
            if re.search(r'<c r="C%d"[^>]*/>' % numero, ligne):
                ligne = poser(ligne, "C", numero, NUMERO_FACTURATION)
            ligne = poser(ligne, "D", numero, e["facture"])
            ligne = poser(ligne, "E", numero, e["lot"])
            ligne = poser(ligne, "F", numero, e["lot"].split("-")[-1])
            ligne = poser(ligne, "G", numero, date_fr(e["date_envoi"]))
            if e.get("remarque"):
                ligne = poser(ligne, "I", numero, e["remarque"])
            feuille = feuille.replace(m.group(0), ligne)

        with zipfile.ZipFile(a.sortie, "w", zipfile.ZIP_DEFLATED) as out:
            for info in z.infolist():
                data = feuille.encode("utf-8") if info.filename == FEUILLE else z.read(info.filename)
                out.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED)

    print(f"Plan écrit : {a.sortie}")
    print(f"  lignes déjà renseignées (non touchées) : {len(deja)}")
    print(f"  lignes remplies                        : {', '.join(c for _, c, _ in remplis) or 'aucune'}")
    print(f"  lignes encore à compléter              : {', '.join(manque) or 'aucune'}")


if __name__ == "__main__":
    main()
