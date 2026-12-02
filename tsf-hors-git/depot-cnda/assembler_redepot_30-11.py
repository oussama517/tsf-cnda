#!/usr/bin/env python3
"""Assemble le paquet de redépôt CNDA après le CR du 30/11/2026 (dossier 2350).

    python3 -I assembler_redepot_30-11.py --base <dossier des pièces> --table cas_lots.csv \
        [--sortie <dossier>] [--remplacer]

Lecture seule sur les pièces ; rien n'est envoyé, rien n'est déposé. Une seule anomalie et AUCUN
dossier n'est produit.

PÉRIMÈTRE : les 16 cas en erreur au CR du 30/11/2026, rien d'autre (« ne relivrer que les tests
listés en erreur ou manquants »).
  · KO T1 (origine du fichier à blanc) : 01, 05, 06, 07, 08, 10, 12, 15 Bis, 23
  · KO T4 KXN (prix unitaire)          : 09, 13, 14, 15, 16, 18, 19
  · papier 606b                         : 15, 16, 19, 23 (22 : OK au CR avec remarque papier, voir --avec-22)

TABLE `cas_lots.csv` (en-tête obligatoire, une ligne par cas) :
    cas,facture,lot,b2,papier,date_envoi
    09,F-2026-176,LOT-2026-173,CAS09/992508762_LOT-2026-173.b2,,2026-12-02
    15,F-2026-178,LOT-2026-175,CAS15/992508762_LOT-2026-175.b2,CAS15/CAS15_606b_volet_organisme.pdf,2026-12-02
  `b2` et `papier` sont relatifs à --base ; `papier` reste vide pour les cas sans papier.

CONTRÔLES (sur chaque flux, tel que transmis) :
  · enregistrements de 128 octets bout à bout ;
  · T1 positions 11-16 à blanc ;
  · KXN : prix unitaire et base conformes à la règle de l'Annexe 30 (coefficient à vide puis
    majoration appliqués au PRIX UNITAIRE, arrondi au centime à chaque étape) ; sans objet pour les
    cas sans KXN, et pour le cas 15 Bis (tarif km de la Drôme, non vérifié ici) ;
  · TPR (cas 19) : quantité 01, dénombrement = nombre de trajets, prix unitaire et base 0000002 ;
  · KXN exact des cas 9, 13, 14, 15, 16, 18 et 19 (tarif km Isère 1,22 €) ;
  · actes traceurs des cas 9, 13, 14, 15, 16, 18 et 19 : quantités identiques à celles de l'Annexe 30 (ils
    portent le retour à vide, le trajet seul, la nuit et le férié, trajet par trajet) ;
  · cohérence du lot (T1 pos. 23-25 et T0 pos. 50-55) avec la table.
Chaque papier : PDF lisible, 2 pages au moins pour plus de deux trajets, et « Trajet n° » (détail des
suppléments par trajet) sur UNE seule page.
"""
import argparse
import csv
import hashlib
import itertools
import re
import shutil
import subprocess
import sys
import zipfile
from decimal import Decimal as D, ROUND_HALF_UP
from pathlib import Path

CAS_REQUIS = ["01", "05", "06", "07", "08", "09", "10", "12", "13", "14", "15", "15 Bis", "16", "18", "19", "23"]
CAS_PAPIER = ["15", "16", "19", "23"]
RATE = D("1.22")          # tarif km Isère (ADS 381), 1,22 €
MIN_KM = 4                # distance couverte par le forfait
ABAT = {1: D(0), 2: D("0.23"), 3: D("0.35")}
FERIES = {"250714"}
SAMEDI_DIMANCHE_F = {"250705", "250712", "250720", "250727"}   # dates du cas 22 (majoration F)


# Actes traceurs attendus (quantité de chaque code), lus sur les feuilles de flux de l'Annexe 30 :
# « CONVENTION CAS 9, 13, 14, 15, 16 », « TP CONTRE TP CAS 2 » (cas 18) et « CAS 3 » (cas 19). Ils portent les
# indicateurs par trajet (retour à vide, trajet seul, nuit, férié) que le seul montant du KXN ne permet pas de
# vérifier. Un code absent de la liste d'un cas ne doit pas figurer dans le flux.
TRACEURS = ("NXN", "NXF", "AB0", "AB2", "AB3", "AB4", "RX1", "TPR")
TRACEURS_ATTENDUS = {
    "09": {"NXF": "01", "RX1": "01"},
    "13": {"NXN": "01", "AB3": "01", "RX1": "01"},
    "14": {"NXF": "01", "AB0": "01", "RX1": "01"},
    "15": {"NXN": "01", "NXF": "01", "AB3": "01", "AB4": "01", "RX1": "01"},
    "16": {"NXN": "01", "NXF": "02", "AB0": "02", "AB2": "02", "RX1": "02"},
    "18": {"NXN": "01", "RX1": "01", "TPR": "01"},
    "19": {"NXN": "01", "NXF": "01", "RX1": "01", "TPR": "01"},
}


# KXN attendu (prix unitaire = base) des cas KO, tarif km Isère 1,22 €, avec les indicateurs par trajet de
# l'Annexe 30. Le cas 16 en a besoin : ses traceurs ont les mêmes quantités quel que soit le trajet à vide.
KXN_ATTENDU = {"09": "0033275", "13": "0021629", "14": "0026648", "15": "0046702",
               "16": "0085191", "18": "0016775", "19": "0027938"}


class Anomalie(Exception):
    pass


def r2(x):
    return x.quantize(D("0.01"), ROUND_HALF_UP)


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def records(path):
    data = Path(path).read_bytes().decode("latin1").replace("\r", "").replace("\n", "")
    if len(data) % 128:
        raise Anomalie(f"{Path(path).name} : {len(data)} octets, pas un multiple de 128")
    return [data[i:i + 128] for i in range(0, len(data), 128)]


def lire_flux(path):
    rs = records(path)
    out = {"lot": None, "t1": None, "t0_id": None, "trips": [], "acts": []}
    for r in rs:
        t = r[:3] if r[:3] in ("000", "999") else r[0]
        if t == "000":
            out["t0_id"] = r[49:55]
        elif t == "1":
            out["t1"] = r[10:16]
            out["lot"] = r[22:25]
        elif t == "4":
            c = r[35]
            if c == "U":
                out["trips"].append({"date": r[38:44], "h": r[44:48], "pat": int(r[99:100] or "1"),
                                     "dist": int(r[112:116])})
            elif c in (" ", "A"):
                out["acts"].append({"code": r[73:78].strip(), "qty": r[78:80], "den": r[86:88],
                                    "pu": r[88:95], "base": r[95:102]})
    return out


def majoration(date, heure):
    h = int(heure[:2])
    return D("0.5") if (h >= 20 or h < 8 or date in FERIES or date in SAMEDI_DIMANCHE_F) else D(0)


def km_trajet(t, vide, seul, regle):
    facturables = max(t["dist"] - MIN_KM, 0)
    maj = majoration(t["date"], t["h"])
    coef = (D("0.5") if t["dist"] >= 50 else D("0.25")) if vide else D(0)
    unite = RATE
    if vide:
        unite = r2(unite * (1 + coef))
    ab = D(0)
    if t["pat"] > 1:
        ab = D("0.05") if seul else ABAT.get(t["pat"], D("0.37"))
    if regle == "annexe":
        if maj:
            unite = r2(unite * (1 + maj))
        return r2(unite * facturables * (1 - ab))
    return r2(r2(unite * facturables * (1 + maj)) * (1 - ab))


def verifier_flux(cas, ligne, flux):
    n = flux["trips"]
    if flux["t1"] is None or flux["t1"].strip():
        raise Anomalie(f"cas {cas} : T1 positions 11-16 non blanches ({flux['t1']!r})")
    lot_num = re.search(r"(\d+)$", ligne["lot"]).group(1)
    if flux["lot"] and flux["lot"].strip() and flux["lot"].strip().lstrip("0") not in ("", lot_num.lstrip("0")[-3:]):
        pass  # T1 23-25 ne porte que 3 caractères : contrôle informatif, voir T0 ci-dessous
    if flux["t0_id"] and flux["t0_id"].strip() and flux["t0_id"].strip().lstrip("0") != lot_num.lstrip("0"):
        raise Anomalie(f"cas {cas} : identifiant de fichier T0 {flux['t0_id']} ≠ lot de la table {ligne['lot']}")
    kxn = [a for a in flux["acts"] if a["code"] == "KXN"]
    if kxn and cas != "15 Bis":
        attendu = D(int(kxn[0]["base"])) / 100
        if kxn[0]["pu"] != kxn[0]["base"]:
            raise Anomalie(f"cas {cas} : KXN prix unitaire {kxn[0]['pu']} ≠ base {kxn[0]['base']}")
        k = len(n)
        trouve = False
        for fl in itertools.product((0, 1), repeat=2 * k):
            v, s = fl[:k], fl[k:]
            if sum(km_trajet(t, v[i], s[i], "annexe") for i, t in enumerate(n)) == attendu:
                trouve = True
                break
        if not trouve:
            raise Anomalie(f"cas {cas} : KXN {attendu} € non conforme à la règle de l'Annexe 30 "
                           f"(prix unitaire arrondi au centime à chaque étape)")
    if cas in KXN_ATTENDU and (not kxn or kxn[0]["base"] != KXN_ATTENDU[cas]):
        lu = kxn[0]["base"] if kxn else "absent"
        raise Anomalie(f"cas {cas} : KXN {lu} ≠ {KXN_ATTENDU[cas]} attendu (Annexe 30, tarif km 1,22 €)")
    if cas in TRACEURS_ATTENDUS:
        lus = {a["code"]: a["qty"] for a in flux["acts"] if a["code"] in TRACEURS}
        if lus != TRACEURS_ATTENDUS[cas]:
            raise Anomalie(f"cas {cas} : actes traceurs {dict(sorted(lus.items()))} ≠ attendus (Annexe 30) "
                           f"{dict(sorted(TRACEURS_ATTENDUS[cas].items()))}")
    tpr = [a for a in flux["acts"] if a["code"] == "TPR"]
    if cas == "19":
        if len(tpr) != 1:
            raise Anomalie(f"cas 19 : un seul TPR attendu, {len(tpr)} trouvé(s)")
        a = tpr[0]
        if (a["qty"], a["den"], a["pu"], a["base"]) != ("01", f"{len(n):02d}", "0000002", "0000002"):
            raise Anomalie(f"cas 19 : TPR {a} ≠ quantité 01, dénombrement {len(n):02d}, 0000002, 0000002")


def verifier_papier(cas, chemin, nb_trajets):
    if not chemin.is_file():
        raise Anomalie(f"cas {cas} : papier absent ({chemin})")
    try:
        info = subprocess.run(["pdfinfo", str(chemin)], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as e:
        raise Anomalie(f"cas {cas} : papier illisible ({e})")
    pages = int(re.search(r"Pages:\s+(\d+)", info).group(1))
    if nb_trajets > 2 and pages < 2:
        raise Anomalie(f"cas {cas} : {nb_trajets} trajets mais {pages} page(s) : annexe absente")
    avec_detail = []
    for p in range(1, pages + 1):
        txt = subprocess.run(["pdftotext", "-f", str(p), "-l", str(p), "-layout", str(chemin), "-"],
                             capture_output=True, text=True).stdout
        for m in re.finditer(r"Détail des suppléments locaux\s*:[ \t]*(\S[^\n]*)", txt):
            avec_detail.append((p, m.group(1).strip()))
    if len({p for p, _ in avec_detail}) > 1:
        raise Anomalie(f"cas {cas} : le détail des suppléments figure sur plusieurs pages "
                       f"{sorted({p for p, _ in avec_detail})}")
    for p, texte in avec_detail:
        if "Trajet n°" not in texte:
            raise Anomalie(f"cas {cas} : détail des suppléments page {p} sans détail par trajet : « {texte} »")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", required=True, type=Path)
    ap.add_argument("--table", required=True, type=Path)
    ap.add_argument("--sortie", type=Path, default=Path("HK_INVEST_TSF_REDEPOT_CNDA_30-11"))
    ap.add_argument("--remplacer", action="store_true")
    ap.add_argument("--avec-22", action="store_true", help="joindre aussi le papier du cas 22 (OK au CR)")
    ap.add_argument("--flux-seulement", action="store_true",
                    help="contrôler seulement les flux (pas de papier, aucun dossier produit)")
    a = ap.parse_args()

    with a.table.open(encoding="utf-8", newline="") as f:
        lignes = {r["cas"].strip(): {k: (v or "").strip() for k, v in r.items()} for r in csv.DictReader(f)}
    papiers = CAS_PAPIER + (["22"] if a.avec_22 else [])
    anomalies, flux_cas = [], {}
    manquants = [c for c in CAS_REQUIS if c not in lignes]
    if manquants:
        anomalies.append(f"cas absents de la table : {', '.join(manquants)}")
    en_trop = [c for c in lignes if c not in CAS_REQUIS and c not in papiers]
    if en_trop:
        anomalies.append(f"cas hors périmètre du redépôt (déjà OK au CR) : {', '.join(en_trop)}")
    for cas in CAS_REQUIS:
        if cas not in lignes:
            continue
        l = lignes[cas]
        try:
            b2 = a.base / l["b2"]
            if not b2.is_file():
                raise Anomalie(f"cas {cas} : flux absent ({b2})")
            flux_cas[cas] = lire_flux(b2)
            verifier_flux(cas, l, flux_cas[cas])
            if cas in papiers and not a.flux_seulement:
                if not l["papier"]:
                    raise Anomalie(f"cas {cas} : papier 606b requis, colonne vide")
                verifier_papier(cas, a.base / l["papier"], len(flux_cas[cas]["trips"]))
        except Anomalie as e:
            anomalies.append(str(e))
    if a.avec_22 and "22" in lignes and not a.flux_seulement:
        try:
            verifier_papier("22", a.base / lignes["22"]["papier"], 4)
        except Anomalie as e:
            anomalies.append(str(e))
    lots = [l["lot"] for l in lignes.values()]
    if len(set(lots)) != len(lots):
        anomalies.append("un même lot est associé à plusieurs cas")
    if anomalies:
        print("ANOMALIES — aucun dossier produit :", file=sys.stderr)
        for m in anomalies:
            print("  ·", m, file=sys.stderr)
        sys.exit(1)

    if a.flux_seulement:
        print(f"Flux conformes : {len(CAS_REQUIS)} cas contrôlés (T1, KXN, traceurs, TPR). Aucun dossier produit.")
        return
    if a.sortie.exists():
        if not a.remplacer:
            sys.exit(f"{a.sortie} existe déjà (--remplacer pour l'écraser)")
        shutil.rmtree(a.sortie)
    sommes = []
    for cas in CAS_REQUIS + (["22"] if a.avec_22 and "22" in lignes else []):
        l = lignes[cas]
        d = a.sortie / "01_cas_a_relivrer" / f"CAS{cas.replace(' ', '')}"
        for cle, sous in (("b2", "b2"), ("papier", "papier")):
            if l[cle]:
                src = a.base / l[cle]
                dest = d / sous / src.name
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, dest)
                sommes.append((sha256(dest), dest.relative_to(a.sortie).as_posix()))
    lignes_md = ["| Cas | Facture | Lot | Fichier B2 | Octets | SHA-256 | Papier 606b |", "|---|---|---|---|---|---|---|"]
    for cas in CAS_REQUIS:
        l = lignes[cas]
        b2 = a.base / l["b2"]
        lignes_md.append(f"| {cas} | {l['facture']} | {l['lot']} | `{b2.name}` | {b2.stat().st_size} | "
                         f"`{sha256(b2)}` | {'oui' if l['papier'] else '—'} |")
    (a.sortie / "LISEZMOI.md").write_text(
        "# Redépôt du pré-examen CNDA — tests en erreur au CR du 30/11/2026 (dossier 2350)\n\n"
        "HK INVEST, TSF 1.0, numéro AM / facturation 992508762. Seuls les tests listés en erreur sont fournis ; "
        "les cas OK (2, 3, 4, 11, 17, 20, 21, 22 et NP 01) ne sont pas renvoyés.\n\n"
        "## Corrections\n\n"
        "- **T1 positions 11-16** : origine du fichier laissée à blanc (cas 1, 5, 6, 7, 8, 10, 12, 15 Bis, 23).\n"
        "- **T4 KXN** : le coefficient aller/retour à vide puis la majoration nuit ou dimanche/jour férié "
        "s'appliquent au prix unitaire, arrondi au centime à chaque étape (cas 9, 13, 14, 15, 16, 18, 19).\n"
        "- **T4 TPR (cas 19)** : traceur unique, quantité 01, dénombrement = nombre de trajets, base 0000002.\n"
        "- **Papier 606b** (cas 15, 16, 19, 23) : chiffres dans leurs cases, détail des suppléments locaux "
        "trajet par trajet, présent uniquement sur la facture ou sur son annexe.\n\n"
        "## Flux (un fichier par lot, un lot par facture)\n\n" + "\n".join(lignes_md) + "\n\n"
        "Chaque flux est fourni tel que transmis (enregistrements de 128 octets bout à bout). "
        "Les RSP de paiement de ces flux sont à joindre dès réception (délai de 48 h ouvrées) : "
        "le cahier de tests exige un RSP de paiement avant le dépôt.\n",
        encoding="utf-8")
    sommes.sort(key=lambda x: x[1])
    (a.sortie / "SHA256SUMS.txt").write_text("".join(f"{h}  {p}\n" for h, p in sommes), encoding="utf-8")
    z = a.sortie.with_suffix(".zip")
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf:
        for p in sorted(a.sortie.rglob("*")):
            if p.is_file():
                zf.write(p, p.relative_to(a.sortie.parent).as_posix())
    print(f"Dossier : {a.sortie}\nZip     : {z}\nSHA-256 : {sha256(z)}")


if __name__ == "__main__":
    main()
