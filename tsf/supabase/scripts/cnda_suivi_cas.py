#!/usr/bin/env python3
"""Reporte un cas CNDA ENVOYÉ dans le dossier de pré-examen, hors dépôt.

    python3 supabase/scripts/cnda_suivi_cas.py --cas 03 --facture F-2026-003 \\
        --lot LOT-2026-003 --id 003 --envoi 2026-09-18T11:45:41Z --file 1E1DC217F5

Trois écritures, toutes tirées du reçu d'envoi — rien n'est déduit :
  · la ligne du cas dans la COPIE DE TRAVAIL du plan Rev6 (l'original, dans
    00_plan_de_tests/original/, n'est jamais ouvert en écriture) ;
  · la ligne du cas dans SUIVI.md et dans README.md.

Une cellule déjà remplie du plan n'est jamais écrasée : un cas ne se consigne
qu'une fois. Le numéro de facturation est celui du plan (992521013).
"""
import argparse
import os
import re
import sys
import zipfile

DOSSIER = os.environ.get(
    "CNDA_DOSSIER_DIR", os.path.expanduser("~/Developer/tsf-hors-git/dossier-preexamen-cnda"))
NUMERO_FACTURATION = "992521013"


def ligne_du_plan(cas: str) -> int:
    """Rangée de l'onglet « NOUVELLE CONVENTION TAXIS » : cas 01 en rangée 5,
    15 Bis intercalé après le 15."""
    if cas == "15BIS":
        return 20
    n = int(cas)
    return n + 4 if n <= 15 else n + 5


def libelle_suivi(cas: str) -> str:
    retenus = {"15", "15BIS", "16", "19", "20", "22", "23"}
    base = "15 Bis" if cas == "15BIS" else cas
    return base + (" ★" if cas in retenus else "")


def remplir_plan(cas: str, valeurs: dict) -> None:
    plan = os.path.join(DOSSIER, "00_plan_de_tests")
    travail = [f for f in os.listdir(plan) if f.endswith("(copie de travail).xlsx")]
    if len(travail) != 1:
        sys.exit("copie de travail du plan introuvable ou ambiguë")
    chemin = os.path.join(plan, travail[0])
    rang = ligne_du_plan(cas)
    zin = zipfile.ZipFile(chemin)
    if zin.testzip() is not None:
        sys.exit("copie de travail abîmée : rien n'est écrit")
    feuille = zin.read("xl/worksheets/sheet4.xml").decode()
    for col, val in zip("CDEFG", valeurs):
        vide = f'<c r="{col}{rang}" s="48"/>'
        if feuille.count(vide) != 1:
            sys.exit(f"cellule {col}{rang} déjà remplie ou introuvable : le cas {cas} est-il déjà consigné ?")
        feuille = feuille.replace(vide, f'<c r="{col}{rang}" s="48" t="inlineStr"><is><t>{val}</t></is></c>')
    provisoire = chemin + ".tmp"
    with zipfile.ZipFile(provisoire, "w") as zout:
        for item in zin.infolist():
            neuf = zipfile.ZipInfo(item.filename, date_time=item.date_time)
            neuf.compress_type = zipfile.ZIP_DEFLATED
            donnees = feuille.encode() if item.filename == "xl/worksheets/sheet4.xml" else zin.read(item.filename)
            zout.writestr(neuf, donnees)
    zin.close()
    if zipfile.ZipFile(provisoire).testzip() is not None:
        os.remove(provisoire)
        sys.exit("la copie réécrite est invalide : rien n'est remplacé")
    os.replace(provisoire, chemin)


def remplir_suivi(cas: str, ligne: str) -> None:
    motif = re.compile(r"^\| " + re.escape(libelle_suivi(cas)) + r" \|.*$", re.M)
    for nom in ("SUIVI.md", "README.md"):
        chemin = os.path.join(DOSSIER, nom)
        texte = open(chemin, encoding="utf-8").read()
        if len(motif.findall(texte)) != 1:
            sys.exit(f"{nom} : ligne du cas {cas} introuvable ou ambiguë")
        open(chemin, "w", encoding="utf-8").write(motif.sub(ligne, texte))


def main() -> None:
    p = argparse.ArgumentParser()
    for opt in ("--cas", "--facture", "--lot", "--id", "--envoi", "--file"):
        p.add_argument(opt, required=True)
    a = p.parse_args()
    if not re.fullmatch(r"\d{2}|15BIS", a.cas):
        sys.exit("--cas attend 01 à 23, ou 15BIS")
    m = re.fullmatch(r"(\d{4})-(\d{2})-(\d{2})T(\d{2}:\d{2}:\d{2})Z", a.envoi)
    if not m:
        sys.exit("--envoi attend un instant UTC AAAA-MM-JJTHH:MM:SSZ")
    date_fr = f"{m.group(3)}/{m.group(2)}/{m.group(1)}"
    papier = "à produire" if a.cas in {"15", "16", "19", "22", "23"} else "non exigé"
    fichier = f"{NUMERO_FACTURATION}_{a.lot}.b2"

    remplir_plan(a.cas, [NUMERO_FACTURATION, a.facture, a.lot, a.id, date_fr])
    remplir_suivi(a.cas, (
        f"| {libelle_suivi(a.cas)} | {a.facture} | {a.lot} | {fichier} | à verser | non exigée | {papier} "
        f"| en attente | envoyé le {date_fr} à {m.group(4)} UTC, accepté par le relais (250, file {a.file}) |"))
    print(f"cas {a.cas} consigné : plan (rangée {ligne_du_plan(a.cas)}), SUIVI.md, README.md")


if __name__ == "__main__":
    main()
