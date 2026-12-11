#!/usr/bin/env python3
"""Redépôt CNDA du 11/12/2026 : assemble les cas 15, 16 et 19 seulement (B2 + papier 606b).
  python3 -I assembler_3_cas_11-12.py --pdfs <dossier des PDF> --sortie ~/HK_INVEST_TSF_REDEPOT_CNDA_11-12 \
      15=F-2026-215/LOT-2026-212 16=F-2026-216/LOT-2026-213 19=F-2026-217/LOT-2026-214
Lecture seule sur la base (supabase db query --linked). Rien n'est envoyé."""
import argparse, hashlib, json, re, shutil, subprocess, sys, zipfile
from pathlib import Path

# Traceurs attendus : Cahier de test Facturation B2 NC TAXIS v03.00.00 (indicateurs par trajet).
TRACEURS = {"15": {"NXN": "01", "NXF": "01", "AB0": "01", "AB3": "01", "RX1": "01"},
            "16": {"NXN": "01", "NXF": "02", "AB0": "02", "AB2": "02", "RX1": "02"},
            "19": {"NXN": "01", "NXF": "01", "RX1": "02", "TPR": "01"}}
CODES = ("NXN", "NXF", "AB0", "AB2", "AB3", "AB4", "RX1", "TPR")

def fin(msg):
    sys.exit("ANOMALIE : " + msg)

def lire_base(nom):
    sql = f"select content from public.transmission_files where filename = '{nom}'"
    r = subprocess.run(["supabase", "db", "query", "--linked", sql, "-o", "json"], capture_output=True, text=True)
    if r.returncode:
        fin("supabase db query : " + (r.stderr or r.stdout).strip()[:300])
    m = re.search(r'"content":\s*("(?:[^"\\]|\\.)*")', r.stdout)
    if not m:
        fin(f"{nom} absent de la base")
    return json.loads(m.group(1))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pdfs", required=True, type=Path)
    ap.add_argument("--sortie", required=True, type=Path)
    ap.add_argument("cas", nargs=3, help="15=F-2026-NNN/LOT-2026-NNN ...")
    a = ap.parse_args()
    lignes = []
    for c in a.cas:
        m = re.fullmatch(r"(15|16|19)=(F-\d{4}-\d+)/(LOT-\d{4}-\d+)", c)
        if not m:
            fin(f"argument illisible : {c}")
        lignes.append(m.groups())
    if sorted(l[0] for l in lignes) != ["15", "16", "19"]:
        fin("il faut exactement les cas 15, 16 et 19")
    sortie = a.sortie
    if sortie.exists():
        fin(f"{sortie} existe déjà : choisissez un autre nom ou supprimez-le")
    resume = []
    for cas, fac, lot in lignes:
        nom = f"992508762_{lot}.b2"
        enreg = [x for x in lire_base(nom).split("\n") if x]
        if any(len(x) != 128 for x in enreg):
            fin(f"{nom} : enregistrement qui n'a pas 128 octets")
        if enreg[1][10:16].strip():
            fin(f"cas {cas} : T1 positions 11-16 non à blanc")
        lus, kxn, t5 = {}, None, None
        for r in enreg:
            if r[0] == "4" and r[35] in (" ", "A"):
                code = r[73:78].strip()
                if code in CODES:
                    lus[code] = r[78:80]
                if code == "TPR" and (r[88:95] != "0000002" or r[95:102] != "0000002"):
                    fin(f"cas {cas} : TPR prix unitaire/base ≠ 0000002")
                if code in ("FX1", "FX2", "KXN", "SX1"):
                    resume.append(f"   cas {cas} {code} qté {r[78:80]} PU {r[88:95]} base {r[95:102]}")
            if r[0] == "5":
                t5 = (int(r[65:73]), int(r[81:89]))
        if lus != TRACEURS[cas]:
            fin(f"cas {cas} : traceurs lus {lus} ≠ attendus {TRACEURS[cas]} (cahier v03)")
        pdf = a.pdfs / f"{fac}_606b_volet_organisme.pdf"
        if not pdf.exists():
            fin(f"PDF manquant : {pdf}")
        d = sortie / f"CAS{cas}"
        d.mkdir(parents=True)
        transmis = "".join(enreg).encode("latin-1")
        (d / nom).write_bytes(transmis)
        shutil.copy(pdf, d / pdf.name)
        resume.append(f"CAS {cas} {fac} {lot} : {len(enreg)} enreg., traceurs OK, T5 AMO+AMC = {sum(t5)/100:.2f} €, "
                      f"SHA transmis {hashlib.sha256(transmis).hexdigest()}")
    zp = sortie.with_suffix(".zip")
    with zipfile.ZipFile(zp, "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(sortie.rglob("*")):
            if f.is_file():
                z.write(f, f"{sortie.name}/{f.relative_to(sortie)}")
    print("\n".join(resume))
    print(f"\nDossier : {sortie}\nZip     : {zp}\nSHA-256 zip : {hashlib.sha256(zp.read_bytes()).hexdigest()}")

main()
