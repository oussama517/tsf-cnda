#!/usr/bin/env python3
"""Suivi des RSP du redépôt CNDA (CR du 30/11/2026) : montant attendu, montant reçu, écart.

    python3 -I suivi_rsp_30-11.py --flux ~/flux-a-controler --table cas_lots.csv \
        [--suivi ~/Developer/tsf-hors-git/dossier-preexamen-cnda/SUIVI.md] \
        [--depuis 2026-12-02T21:00] [--sortie suivi_rsp.md]

Lecture seule. Sans --suivi : tableau des montants ATTENDUS (rien n'est encore reçu). Avec --suivi :
compare chaque cas au RSP que `cnda_rapprocher.py` a écrit dans la colonne RSP de SUIVI.md.

MONTANT ATTENDU = part organisme + part complémentaire du type 5 du flux (positions 66-73 + 82-89).
Vérifié sur les 11 RSP 531 du 27/11/2026 : écart nul pour chacun (cas 2, 3, 4, 9, 11, 13, 14, 15, 16, 21, 22).

Un retour reçu AVANT --depuis (date de l'envoi des nouveaux lots) est ignoré : les cas ont déjà reçu des RSP
sur leurs anciens lots, et ils ne valent pas pour les lots renvoyés.
Les cas hors tiers payant (18, 19) n'ont pas de RSP attendu (confirmation du CNDA du 23/10/2026).

États : EN ATTENTE · PAYÉ CONFORME · PAYÉ ÉCART · REJET 900 · À EXAMINER · SANS RSP (HTP).
"""
import argparse
import csv
import re
import sys
from pathlib import Path

HTP = {"18", "19"}


def cas_norm(c):
    return re.sub(r"^0+(?=\d)", "", c.strip())


def montant_attendu(chemin):
    d = Path(chemin).read_bytes().decode("latin1").replace("\n", "").replace("\r", "")
    rs = [d[i:i + 128] for i in range(0, len(d), 128)]
    t5 = next((r for r in rs if r[0] == "5"), None)
    if t5 is None:
        raise SystemExit(f"{chemin} : pas de type 5")
    amo, amc = int(t5[65:73]), int(t5[81:89])
    return amo + amc


def lire_suivi(chemin):
    """cas -> texte de la colonne RSP (la huitième), comme l'écrit cnda_rapprocher.py."""
    out = {}
    for l in Path(chemin).read_text(encoding="utf-8").splitlines():
        if not l.startswith("| "):
            continue
        cols = l.split("|")
        if len(cols) > 8:
            out[cas_norm(cols[1].replace("★", ""))] = cols[8].strip()
    return out


def etat(cas, attendu, texte, depuis):
    if cas in HTP:
        return "SANS RSP (HTP)", "", ""
    if not texte:
        return "EN ATTENTE", "", ""
    m = re.search(r"reçu (\d{4}-\d\d-\d\d) (\d\d:\d\d) UTC", texte)
    recu = f"{m.group(1)}T{m.group(2)}" if m else ""
    if recu and recu < depuis:
        return "EN ATTENTE", "", f"RSP ancien ({recu}) ignoré"
    if texte.startswith("900"):
        return "REJET 900", "", recu
    m = re.match(r"531 — paiement ([\d\s,]+) €", texte)
    if not m:
        return "À EXAMINER", "", texte[:40]
    paye = int(round(float(m.group(1).replace(" ", "").replace(",", ".")) * 100))
    return ("PAYÉ CONFORME" if paye == attendu else "PAYÉ ÉCART"), f"{paye / 100:.2f}".replace(".", ","), recu


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--flux", required=True, type=Path)
    ap.add_argument("--table", required=True, type=Path)
    ap.add_argument("--suivi", type=Path)
    ap.add_argument("--depuis", default="2026-12-02T21:00")
    ap.add_argument("--sortie", type=Path)
    a = ap.parse_args()

    with a.table.open(encoding="utf-8", newline="") as f:
        lignes = [{k: (v or "").strip() for k, v in r.items()} for r in csv.DictReader(f)]
    suivi = lire_suivi(a.suivi) if a.suivi else {}

    lib = ["| Cas | Facture | Lot | Montant attendu | RSP reçu | État | Détail |", "|---|---|---|---|---|---|---|"]
    compte = {}
    for l in lignes:
        cas = cas_norm(l["cas"])
        chemin = a.flux / l["b2"]
        att = montant_attendu(chemin)
        e, recu, detail = etat(cas, att, suivi.get(cas, ""), a.depuis)
        compte[e] = compte.get(e, 0) + 1
        attendu = "—" if cas in HTP else f"{att / 100:.2f} €".replace(".", ",")
        lib.append(f"| {l['cas']} | {l['facture']} | {l['lot']} | {attendu} | {recu + ' €' if recu else '—'} | **{e}** | {detail} |")
    sortie = "\n".join(lib)
    resume = " · ".join(f"{n} {e}" for e, n in sorted(compte.items()))
    attendus = sum(1 for l in lignes if cas_norm(l["cas"]) not in HTP)
    conformes = compte.get("PAYÉ CONFORME", 0)
    sortie += f"\n\nRésumé : {resume}\nRSP de paiement conformes : {conformes}/{attendus}"
    if conformes == attendus:
        sortie += "\n→ Tous les RSP attendus sont reçus et conformes : le dépôt peut être préparé."
    else:
        sortie += "\n→ Dépôt à ne pas faire tant que tous les RSP de paiement attendus ne sont pas conformes."
    print(sortie)
    if a.sortie:
        a.sortie.write_text(sortie + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
