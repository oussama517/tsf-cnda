#!/usr/bin/env python3
"""Exporte les flux du redépôt dans le dossier --base, tels qu'ils ont été transmis, et écrit la table de l'assembleur.

    cd ~/Developer/tsf && python3 -I preparer_base_redepot_30-11.py --base ~/redepot-base

Lecture seule sur la base (supabase db query --linked). Chaque fichier est écrit « tel qu'il est parti » : enregistrements
de 128 octets bout à bout, sans séparateur. Le SHA-256 de chaque fichier est comparé à celui du fichier réellement envoyé
(lots 188 à 203 : tableau du 02/12 ; lots 208 à 211 : relevé du 07/12). Un écart arrête le script."""
import argparse, csv, hashlib, io, json, re, subprocess, sys
from pathlib import Path

TABLE = """cas,facture,lot,b2,papier,date_envoi
01,F-2026-191,LOT-2026-188,CAS01/992508762_LOT-2026-188.b2,,2026-12-02
05,F-2026-192,LOT-2026-189,CAS05/992508762_LOT-2026-189.b2,,2026-12-02
06,F-2026-193,LOT-2026-190,CAS06/992508762_LOT-2026-190.b2,,2026-12-02
07,F-2026-194,LOT-2026-191,CAS07/992508762_LOT-2026-191.b2,,2026-12-02
08,F-2026-195,LOT-2026-192,CAS08/992508762_LOT-2026-192.b2,,2026-12-02
09,F-2026-196,LOT-2026-193,CAS09/992508762_LOT-2026-193.b2,,2026-12-02
10,F-2026-197,LOT-2026-194,CAS10/992508762_LOT-2026-194.b2,,2026-12-02
12,F-2026-198,LOT-2026-195,CAS12/992508762_LOT-2026-195.b2,,2026-12-02
13,F-2026-199,LOT-2026-196,CAS13/992508762_LOT-2026-196.b2,,2026-12-02
14,F-2026-200,LOT-2026-197,CAS14/992508762_LOT-2026-197.b2,,2026-12-02
15,F-2026-211,LOT-2026-208,CAS15/992508762_LOT-2026-208.b2,CAS15/F-2026-211_606b_volet_organisme.pdf,2026-12-07
15 Bis,F-2026-202,LOT-2026-199,CAS15Bis/992508762_LOT-2026-199.b2,,2026-12-02
16,F-2026-212,LOT-2026-209,CAS16/992508762_LOT-2026-209.b2,CAS16/F-2026-212_606b_volet_organisme.pdf,2026-12-07
18,F-2026-204,LOT-2026-201,CAS18/992508762_LOT-2026-201.b2,,2026-12-02
19,F-2026-213,LOT-2026-210,CAS19/992508762_LOT-2026-210.b2,CAS19/F-2026-213_606b_volet_organisme.pdf,2026-12-07
22,F-2026-174,LOT-2026-171,CAS22/992508762_LOT-2026-171.b2,CAS22/F-2026-174_606b_volet_organisme.pdf,2026-11-25
23,F-2026-214,LOT-2026-211,CAS23/992508762_LOT-2026-211.b2,CAS23/F-2026-214_606b_volet_organisme.pdf,2026-12-07
"""
# SHA-256 « transmis » des fichiers réellement envoyés (lot 171 : non contrôlé ici).
ATTENDU = {
 188: "8850cac5f61ed5288e65401312eff8c669ce2148fa383cf665dc0eabbf83d82e",
 189: "449769cf24e50def2f479ed424e1d7d832ef9b90b61e39fbef465b0addddcba2",
 190: "24031fc452029b46d8359ff98fdabce84e5cd92c99d6216f1692f6efa9ff565c",
 191: "e1a522241e8a625c10c160ba2dcf37a5982844c4cf01aa66f50e958ffb71a172",
 192: "a2a469cefaf3e324d7e12ef5b2fcdf591f68eb872dc087cde254937ca6a989b6",
 193: "57cbe6a64343ca28c93df015adccd991f829e927fbe5aafd5b859142682c774c",
 194: "a3e4d9ee9092be1ab16090f43f5dd4ad3f3e5ee54b5d885159be80a214e8a189",
 195: "e33a217685ec09a9490e80b18521f31b10eeae0498192d8c938517b987ff1f04",
 196: "de1723d7b9e9d190844e5aa540b824afc16c7b143fffe24658f0274b4de3ef1d",
 197: "0ca66f7c5b362eca1f742962b17418d1d521890f78984b80d0c7072cdb8105f7",
 199: "edefdaaf77b9a0b8288c11140b15167e8f0909345510e1bbb4947dff323126ba",
 201: "ffbe42e4dc8a48abfb5f98274f88e54d0bc492a18e6973171658d655c67432f8",
 208: "e2038e1e9919c78e3b2d77ce2fa7f1f964f3388cef74ea98001a9b4dc2da0641",
 209: "a6cda93694d0ba71df8cb1568b30c348fe101a2e35f6ae253bc915fbde8a83c7",
 210: "5beaf28b725d734c45f984e0d8f1357f628e8b0688d332ff076da51901dedffe",
 211: "fa89a1200eac334647b90c8e8268b515332758685d59f70367c504064697a3fd",
}

def lignes_json(brut):
    dec, i, objets = json.JSONDecoder(), 0, []
    while True:
        m = re.search(r"[\[{]", brut[i:])
        if not m:
            break
        try:
            obj, fin = dec.raw_decode(brut[i + m.start():])
        except ValueError:
            break
        i += m.start() + fin
        if isinstance(obj, list):
            return obj
        objets.append(obj)
    for o in objets:
        if "rows" in o:
            return o["rows"]
    if objets and all("filename" in o for o in objets):
        return objets
    sys.exit("réponse illisible : " + brut.strip()[:300])

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--base", required=True, type=Path)
    ap.add_argument("--json", type=Path, help="test sans base : lignes {filename, content}")
    a = ap.parse_args()
    lignes_table = list(csv.DictReader(io.StringIO(TABLE)))
    noms = [Path(l["b2"]).name for l in lignes_table]
    if a.json:
        lignes = lignes_json(a.json.read_text(encoding="utf-8"))
    else:
        liste = ",".join(f"'{n}'" for n in noms)
        sql = f"select filename, content from public.transmission_files where filename in ({liste}) order by filename"
        r = subprocess.run(["supabase", "db", "query", "--linked", sql, "-o", "json"], capture_output=True, text=True)
        if r.returncode:
            sys.exit("supabase db query a échoué : " + (r.stderr or r.stdout).strip()[:300])
        lignes = lignes_json(r.stdout)
    par_nom = {l["filename"]: l["content"] for l in lignes}
    manque = [n for n in noms if n not in par_nom]
    if manque:
        sys.exit("fichiers absents de la base : " + ", ".join(manque))
    ecarts = []
    print(f"{'CAS':<8} {'LOT':<14} {'ENREG.':>6}  SHA-256 transmis")
    for l in lignes_table:
        nom = Path(l["b2"]).name
        enreg = [x for x in par_nom[nom].split("\n") if x]
        if any(len(x) != 128 for x in enreg):
            sys.exit(f"{nom} : enregistrement qui n'a pas 128 octets")
        transmis = "".join(enreg).encode("latin-1")
        sha = hashlib.sha256(transmis).hexdigest()
        lot = int(re.search(r"LOT-\d{4}-(\d+)", l["lot"]).group(1))
        etat = "" if lot not in ATTENDU else ("  = envoyé" if ATTENDU[lot] == sha else "  ≠ ENVOYÉ !")
        if etat.startswith("  ≠"):
            ecarts.append(l["lot"])
        dossier = a.base / Path(l["b2"]).parent
        dossier.mkdir(parents=True, exist_ok=True)
        (a.base / l["b2"]).write_bytes(transmis)
        print(f"{l['cas']:<8} {l['lot']:<14} {len(enreg):>6}  {sha[:16]}…{etat}")
    (a.base / "cas_lots.csv").write_text(TABLE, encoding="utf-8")
    print(f"\n{len(lignes_table)} flux écrits dans {a.base} ; table : {a.base / 'cas_lots.csv'}")
    if ecarts:
        sys.exit("ÉCART avec le fichier envoyé : " + ", ".join(ecarts) + " — ne rien déposer")

if __name__ == "__main__":
    main()
