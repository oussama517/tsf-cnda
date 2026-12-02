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

Avec --commandes, le script imprime aussi une commande `cnda_envoi.sh` par lot (une par lot, à lancer une
à une), avec la bonne valeur de --sha256. Il refuse de les imprimer si l'empreinte « transmis » d'un lot
n'est pas celle du tableau de `cnda_preparer_cas.sh` (ATTENDU_TRANSMIS, ou --attendu <fichier lot,sha>).

Pour tester sans base : --json <fichier> (lignes {"filename": ..., "content": ...}).
"""
import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

# SHA-256 « transmis » du tableau de cnda_preparer_cas.sh du 02/12/2026 (lots 188 à 203).
ATTENDU_TRANSMIS = {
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
    198: "d4b3e66e22345d3532fe9d4206a89010f7cf60b162058739c6fa9417ebe9e647",
    199: "edefdaaf77b9a0b8288c11140b15167e8f0909345510e1bbb4947dff323126ba",
    200: "6c4bb7e35bb140551d0c22f375f0dbf82676941dfe6a05882ad082d2ef314530",
    201: "ffbe42e4dc8a48abfb5f98274f88e54d0bc492a18e6973171658d655c67432f8",
    202: "c75ca2c918630a83d0ee221a396c3052ec6e85791c96c00cd88b42c7a9e60ea1",
    203: "a34da8e8669d09e85caf51a00bd394f923edf65f046f4804ad999d904d9f7ced",
}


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
    ap.add_argument("--commandes", action="store_true", help="imprimer une commande cnda_envoi.sh par lot")
    ap.add_argument("--exclure", default="", help="lots déjà envoyés, séparés par des virgules (ex. 188)")
    ap.add_argument("--projet", help="référence du projet Supabase (pour --commandes)")
    ap.add_argument("--email", help="compte de la société (pour --commandes)")
    ap.add_argument("--attendu", type=Path, help="fichier « lot,sha » remplaçant ATTENDU_TRANSMIS")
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

    attendu = dict(ATTENDU_TRANSMIS)
    if a.attendu:
        attendu = {int(l.split(",")[0]): l.split(",")[1].strip()
                   for l in a.attendu.read_text(encoding="utf-8").splitlines() if "," in l}
    if a.commandes and not (a.projet and a.email):
        sys.exit("--commandes demande --projet et --email")
    exclus = {int(x) for x in a.exclure.split(",") if x.strip()}
    commandes, anomalies = [], []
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
        sha_transmis = hashlib.sha256(transmis.encode('latin-1')).hexdigest()
        sha_base = hashlib.sha256(en_base).hexdigest()
        print(f"    transmis {sha_transmis}")
        print(f"    base     {sha_base}")
        m = re.search(r"LOT-\d{4}-(\d+)\.b2$", l["filename"])
        lot = int(m.group(1)) if m else None
        if lot in attendu and attendu[lot] != sha_transmis:
            anomalies.append(f"LOT-2026-{lot} : SHA transmis {sha_transmis} ≠ tableau {attendu[lot]}")
        if lot is not None and lot not in exclus:
            commandes.append((lot, sha_base))
    print(f"\n{len(lignes)} fichier(s) écrit(s) dans {a.sortie}")
    if anomalies:
        print("\nANOMALIES — aucune commande produite :", file=sys.stderr)
        for m_ in anomalies:
            print("  ·", m_, file=sys.stderr)
        sys.exit(1)
    if a.commandes:
        print(f"\n# {len(commandes)} commande(s) — à lancer UNE PAR UNE, en vérifiant HTTP 200 / envoye true / accepte\n")
        for lot, sha in commandes:
            print(f"./supabase/scripts/cnda_envoi.sh --projet {a.projet} --lot LOT-2026-{lot:03d} "
                  f'--societe "TAXIS CNDA" --destination 01348@348.01.rss.fr '
                  f"--expediteur 992508762@b2.investhk.fr --agrement TESTCNDA0100 "
                  f"--sha256 {sha} --email {a.email}\n")


if __name__ == "__main__":
    main()
