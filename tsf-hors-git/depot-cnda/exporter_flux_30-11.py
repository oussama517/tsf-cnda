#!/usr/bin/env python3
"""Exporte les fichiers B2 préparés (pas encore envoyés) pour les contrôler avant tout envoi.

    cd tsf && python3 -I ../tsf-hors-git/depot-cnda/exporter_flux_30-11.py \
        --lots 188-203 --sortie ~/flux-a-controler [--table cas_lots.csv --cas-lots <liste>]

Lecture seule : la base est lue par `supabase db query --linked` (projet lié, comme cnda_depot.py).
Chaque fichier est écrit « tel qu'il partira » : les enregistrements de 128 octets bout à bout, sans
séparateur. Deux empreintes sont affichées pour chaque lot :
  · SHA « transmis » : celui du fichier tel qu'il partira ; c'est la dernière colonne du tableau de
    `cnda_preparer_cas.sh` ;
  · SHA « base » : celui du fichier tel que la base le garde (un enregistrement par ligne) ; c'est la valeur
    de `--sha256` de `cnda_envoi.sh`.

Pour tester sans base : --json <fichier> (lignes {"filename": ..., "content": ...}).
"""
import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path


def lignes_json(brut):
    """Réponse `supabase db query -o json` : tableau, objet {"rows": [...]} ou un objet par ligne."""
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
        if o.get("_tag") == "Error" or "error" in o:
            raise SystemExit("erreur de la base : " + json.dumps(o)[:300])
    if objets:
        return objets
    raise SystemExit("réponse illisible : " + brut.strip()[:300])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--lots", help="intervalle de numéros de lot, par exemple 188-203")
    ap.add_argument("--sortie", required=True, type=Path)
    ap.add_argument("--json", type=Path, help="lire les lignes dans ce fichier au lieu de la base")
    a = ap.parse_args()

    if a.json:
        lignes = lignes_json(a.json.read_text(encoding="utf-8"))
    else:
        if not a.lots or not re.fullmatch(r"\d{1,4}-\d{1,4}", a.lots):
            sys.exit("--lots attendu au format 188-203")
        debut, fin = (int(x) for x in a.lots.split("-"))
        sql = ("select filename, content from public.transmission_files "
               f"where substring(filename from 'LOT-\\d{{4}}-(\\d+)\\.b2$')::int between {debut} and {fin} "
               "order by filename")
        r = subprocess.run(["supabase", "db", "query", "--linked", sql, "-o", "json"],
                           capture_output=True, text=True)
        if r.returncode:
            sys.exit("supabase db query a échoué : " + (r.stderr or r.stdout).strip()[:300])
        lignes = lignes_json(r.stdout)
    if not lignes:
        sys.exit("aucun fichier trouvé")

    a.sortie.mkdir(parents=True, exist_ok=True)
    print(f"{'FICHIER':<28} {'TRANSMIS':>8} {'BASE':>6}  SHA transmis / SHA base (--sha256 de cnda_envoi.sh)")
    for l in sorted(lignes, key=lambda x: x["filename"]):
        enregistrements = [x for x in l["content"].split("\n") if x]
        transmis = "".join(enregistrements)
        if any(len(x) != 128 for x in enregistrements):
            sys.exit(f"{l['filename']} : enregistrement qui n'a pas 128 octets")
        chemin = a.sortie / l["filename"]
        chemin.write_bytes(transmis.encode("latin-1"))
        en_base = l["content"].encode("latin-1")
        print(f"{l['filename']:<28} {len(transmis):>8} {len(en_base):>6}")
        print(f"    transmis {hashlib.sha256(transmis.encode('latin-1')).hexdigest()}")
        print(f"    base     {hashlib.sha256(en_base).hexdigest()}")
    print(f"\n{len(lignes)} fichier(s) écrit(s) dans {a.sortie}")


if __name__ == "__main__":
    main()
