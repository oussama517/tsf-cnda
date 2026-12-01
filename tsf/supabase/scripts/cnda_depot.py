#!/usr/bin/env python3
"""Dossier de pré-examen CNDA : construit depuis le dossier de preuves, vérifié contre la base.

    python3 supabase/scripts/cnda_depot.py [--dossier <preuves>] [--journaux <journaux d'envoi>]
        [--sortie <dossier>] [--societe "TAXIS CNDA"] [--remplacer]

Lecture seule : la base est lue par `supabase db query --linked` ; rien n'est envoyé, rien
n'est déposé, le dossier de preuves n'est pas modifié.

DEUX ÉTATS, un seul contrôle. Le cahier (p. 6) et le volet (§ 2.1) exigent, avant le dépôt,
un RSP de paiement pour chaque flux et aucun message de service en suspens.
  · Tant qu'un cas passant n'a pas son RSP 531, ou qu'un 900, un retour inattendu ou non
    rattaché est en suspens : HK_INVEST_TSF_PREEXAM_CNDA_EN_ATTENTE_RSP(.zip), dossier de
    travail, avec 05_RSP_EN_ATTENTE/README_RSP_EN_ATTENTE.txt et les RSP déjà reçus.
  · Sinon : HK_INVEST_TSF_PREEXAM_CNDA_FINAL(.zip), avec les RSP bruts dans 05_RSP_recus/.
Aucun RSP n'est simulé : seuls les retours réellement reçus, bruts, sous leur empreinte.

CONTENU. 00_Synthese (synthèse PDF, tableau CSV) · 01_Plan_de_tests (Rev6 complété) ·
02_Cas_passants (B2 tels que transmis, 606b des cas « B2 + PAPIER », preuve d'envoi) ·
03_Cas_non_passants · 04_Test_technique (flux, 2111 brut, captures) · 05_RSP_… ·
06_Securisation_des_donnees · 07_Tracabilite_interne (journal des envois, B2 lisibles,
provenance des 606b, captures de préparation) · SHA256SUMS.txt.

Avant toute écriture, chaque pièce est vérifiée :
  · plan : original intact (empreinte) ; facture, lot, identifiant de fichier et date d'envoi
    de chaque cas conformes à la base ;
  · B2 : enregistrements de 128 octets dont l'empreinte (un enregistrement par ligne) est
    celle du fichier stocké en base et de la tentative d'envoi acceptée ; version lisible
    identique ;
  · test technique : flux égal au fichier du lot à la seule zone émetteur du type 0 près
    (positions 6-19 = XXXXXXXXXXXXXX), message de service brut identique à la base ;
  · retours : brut identique à son empreinte ;
  · copies d'écran : chacune listée dans son explication, empreinte comprise.
Une seule anomalie, et aucun dossier n'est produit.
"""
import argparse
import base64
import datetime as dt
import hashlib
import html
import json
import os
import re
import shutil
import subprocess
import time
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from zoneinfo import ZoneInfo

ICI = os.path.dirname(os.path.abspath(__file__))
PARIS = ZoneInfo("Europe/Paris")
NOM_TRAVAIL = "HK_INVEST_TSF_PREEXAM_CNDA_EN_ATTENTE_RSP"
NOM_FINAL = "HK_INVEST_TSF_PREEXAM_CNDA_FINAL"
PLAN_DEPOSE = "Plan de tests - CONVENTION TAXIS_Rev6 - HK INVEST - TSF.xlsx"
EMETTEUR_ALTERE = b"XXXXXXXXXXXXXX"
HTP = {"17", "18", "19", "20"}  # hors tiers payant : aucun RSP attendu


class Anomalie(Exception):
    pass


# --------------------------------------------------------------------------- base


def _lignes_json(brut):
    """Lignes d'une réponse `supabase db query -o json`, quelle qu'en soit la forme selon la version
    du CLI : tableau, objet {"rows": [...]}, ou un objet par ligne. Lève ValueError sur une erreur."""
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
            raise ValueError(json.dumps(o)[:300])
    if objets:
        return objets
    raise ValueError(brut.strip()[:300])


def interroger(projet_dir, sql):
    # Trois essais : le CLI peut répondre par une erreur passagère (connexion, jeton de session).
    dernier = ""
    for essai in range(3):
        if essai:
            time.sleep(3)
        r = subprocess.run(["supabase", "db", "query", "--linked", sql, "-o", "json"],
                           cwd=projet_dir, capture_output=True, text=True)
        if r.returncode != 0:
            dernier = (r.stderr or r.stdout).strip()[:300]
            continue
        try:
            return _lignes_json(r.stdout)
        except ValueError as e:
            dernier = str(e)
    raise Anomalie(f"lecture de la base impossible : {dernier}")


def instant(texte):
    """Horodatage Postgres (« 2026-09-18 11:17:23.7461+00 ») → datetime UTC, à la seconde."""
    m = re.match(r"(\d{4}-\d\d-\d\d)[ T](\d\d:\d\d:\d\d)", texte or "")
    if not m:
        return None
    return dt.datetime.fromisoformat(f"{m.group(1)}T{m.group(2)}+00:00")


def paris(moment, avec_heure=True):
    local = moment.astimezone(PARIS)
    return local.strftime("%d/%m/%Y %H:%M:%S" if avec_heure else "%d/%m/%Y")


def lire_base(projet_dir, societe):
    s = societe.replace("'", "''")
    lots = interroger(projet_dir, f"""
        select b.number as lot, f.filename as fichier, f.sha256, t.invoice_number as facture,
               t.b2_file_id as id_fichier, t.sent_at::text as envoi, t.status as statut
        from public.transmission_batches b
        join public.companies c on c.id = b.company_id
        join public.transmission_files f on f.batch_id = b.id
        left join public.teletransmissions t on t.batch_id = b.id
        where c.name = '{s}' order by b.number""")
    retours = interroger(projet_dir, f"""
        select r.id, r.kind, r.reference, r.filename, r.sha256, r.received_at::text as recu,
               b.number as lot, i.number as facture, r.content
        from public.return_files r
        join public.companies c on c.id = r.company_id
        left join public.transmission_batches b on b.id = r.batch_id
        left join public.invoices i on i.id = r.invoice_id
        where c.name = '{s}' order by r.received_at""")
    envois = interroger(projet_dir, f"""
        select b.number as lot, t.attempt_number::text as tentative, t.status::text as statut,
               t.smtp_subject as sujet, t.compostage, t.content_sha256 as sha256,
               coalesce(nullif(t.remote_message_id, ''), t.smtp_message_id) as relais
        from public.transmissions t
        join public.transmission_batches b on b.id = t.batch_id
        join public.companies c on c.id = t.company_id
        where c.name = '{s}' order by b.number, t.attempt_number""")
    par_lot, tentatives = {}, {}
    for l in lots:
        if l["lot"] in par_lot:
            raise Anomalie(f"{l['lot']} : plusieurs fichiers ou transmissions en base")
        par_lot[l["lot"]] = l
    for t in envois:
        tentatives.setdefault(t["lot"], []).append(t)
    return par_lot, tentatives, retours


# --------------------------------------------------------------------------- plan


NS = {"m": "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
      "r": "http://schemas.openxmlformats.org/officeDocument/2006/relationships"}


def lire_plan(chemin):
    """Lignes de l'onglet NOUVELLE CONVENTION TAXIS, colonne → valeur."""
    z = zipfile.ZipFile(chemin)
    partages = []
    if "xl/sharedStrings.xml" in z.namelist():
        for si in ET.fromstring(z.read("xl/sharedStrings.xml")).findall("m:si", NS):
            partages.append("".join(t.text or "" for t in si.iter(f"{{{NS['m']}}}t")))
    classeur = ET.fromstring(z.read("xl/workbook.xml"))
    liens = {r.get("Id"): r.get("Target") for r in ET.fromstring(z.read("xl/_rels/workbook.xml.rels"))}
    feuille = next((f for f in classeur.find("m:sheets", NS) if f.get("name") == "NOUVELLE CONVENTION TAXIS"), None)
    if feuille is None:
        raise Anomalie("plan : onglet « NOUVELLE CONVENTION TAXIS » introuvable")
    cible = liens[feuille.get(f"{{{NS['r']}}}id")].lstrip("/")
    racine = ET.fromstring(z.read(cible if cible.startswith("xl/") else "xl/" + cible))
    lignes = []
    for row in racine.iter(f"{{{NS['m']}}}row"):
        valeurs = {}
        for c in row.findall("m:c", NS):
            v, t = c.find("m:v", NS), c.get("t")
            if t == "s" and v is not None:
                val = partages[int(v.text)]
            elif t == "inlineStr":
                val = "".join(x.text or "" for x in c.iter(f"{{{NS['m']}}}t"))
            else:
                val = v.text if v is not None else ""
            valeurs[re.match(r"[A-Z]+", c.get("r")).group(0)] = (val or "").strip()
        lignes.append(valeurs)
    entete = next((i for i, l in enumerate(lignes) if l.get("A") == "N° CAS"), None)
    if entete is None:
        raise Anomalie("plan : en-tête « N° CAS » introuvable")
    return [l for l in lignes[entete + 1:] if l.get("A")]


def dossier_cas(cas):
    if cas.startswith("NP"):
        return "NP" + cas[2:].strip().zfill(2)
    if cas.lower().startswith("tech"):
        return "TECH" + cas[4:].strip()
    m = re.fullmatch(r"(\d+)( Bis)?", cas)
    if not m:
        raise Anomalie(f"plan : numéro de cas illisible « {cas} »")
    return f"CAS{int(m.group(1)):02d}" + ("BIS" if m.group(2) else "")


# --------------------------------------------------------------------------- pièces


def sha(chemin):
    return hashlib.sha256(open(chemin, "rb").read()).hexdigest()


def enregistrements(chemin):
    b = open(chemin, "rb").read()
    if not b or len(b) % 128:
        raise Anomalie(f"{chemin} : {len(b)} octets, pas une suite d'enregistrements de 128")
    return [b[i:i + 128] for i in range(0, len(b), 128)]


def empreinte_en_base(recs):
    return hashlib.sha256(b"\n".join(recs)).hexdigest()


def numero_facture_b2(recs):
    """Numéro de facture du type 2 (positions 27-35), comme le relit le rapprochement."""
    for r in recs:
        if r[:1] == b"2" and r[35:36] != b"E":
            return r[26:35].decode("ascii")
    return None


def captures_listees(explication, dossier):
    """Copies d'écran d'une explication : chacune listée avec son empreinte, et présente."""
    texte = open(explication, encoding="utf-8").read()
    listees = dict(re.findall(r"`(captures/[^`]+)`[^\n]*?\b([0-9a-f]{64})\b", texte))
    presentes = {f"captures/{n}" for n in os.listdir(os.path.join(dossier, "captures"))
                 if not n.startswith(".")} if os.path.isdir(os.path.join(dossier, "captures")) else set()
    if not listees:
        raise Anomalie(f"{explication} : aucune copie d'écran listée avec son empreinte")
    for rel, attendue in listees.items():
        if rel not in presentes:
            raise Anomalie(f"{dossier}/{rel} : listée dans l'explication, absente du dossier")
        if sha(os.path.join(dossier, rel)) != attendue:
            raise Anomalie(f"{dossier}/{rel} : empreinte différente de celle de l'explication")
    for rel in presentes - set(listees):
        raise Anomalie(f"{dossier}/{rel} : présente mais absente de l'explication")
    return sorted(listees)


# --------------------------------------------------------------------------- retours


def corps_decode(brut):
    texte = brut.replace("\r\n", "\n")
    if "\n\n" not in texte:
        return texte
    entetes, corps = texte.split("\n\n", 1)
    if "content-transfer-encoding: base64" in entetes.lower():
        try:
            return base64.b64decode("".join(corps.split())).decode("latin-1")
        except Exception:
            return corps
    return corps


def rattacher(retours, lots_par_facture, numeros_b2):
    """Chaque retour → lot(s) : lien du serveur, sinon numéros de facture B2 cités dans le brut.

    Un RSP NOEMIE peut regrouper plusieurs factures : il est alors rattaché à chacune, et son
    brut figure dans le dossier de chacun des cas concernés.
    """
    rattaches, orphelins = [], []
    for r in retours:
        lots = []
        if r.get("lot"):
            lots = [r["lot"]]
        elif r.get("facture") and lots_par_facture.get(r["facture"]):
            lots = [lots_par_facture[r["facture"]]]
        # Le lien du serveur n'en désigne qu'une : un RPCT règle souvent plusieurs factures,
        # on y ajoute tous les lots dont le n° de facture B2 est cité dans le brut.
        clair = corps_decode(r.get("content") or "")
        lots = sorted(set(lots) | {l for n, l in numeros_b2.items() if n in clair})
        if lots:
            rattaches.extend(dict(r, lot=lot) for lot in lots)
        else:
            orphelins.append(r)
    return rattaches, orphelins


# --------------------------------------------------------------------------- rendu


STYLE = """
body { font-family: 'Helvetica Neue', Helvetica, Arial, sans-serif; font-size: 9.5px; color: #1b2230; line-height: 1.35; }
h1 { font-size: 16px; color: #0f2c52; margin: 0 0 4px 0; }
h2 { font-size: 12px; color: #0f2c52; margin: 14px 0 4px 0; }
h3 { font-size: 10.5px; color: #0f2c52; margin: 10px 0 3px 0; }
p { margin: 0 0 6px 0; }
table { border-collapse: collapse; width: 100%; margin: 3px 0 8px 0; }
th { background: #e6ecf3; color: #0f2c52; font-weight: bold; text-align: left; }
td, th { border: 0.6px solid #b7c2cf; padding: 2.5px 4px; font-size: 8px; vertical-align: top; }
th.cle { width: 24%; }
code { font-family: Menlo, monospace; font-size: 8px; }
pre { font-family: Menlo, monospace; font-size: 8px; }
td.cite { background: #f2f5f9; border: 0.6px solid #c9d3de; font-size: 9px; }
td.code { background: #f5f6f8; border: 0.6px solid #d3d8df; }
.meta { color: #56627a; font-size: 8.5px; }
.bandeau td { font-size: 9.5px; padding: 6px 8px; }
td.provisoire { background: #fdf0d8; border: 1px solid #c98a12; color: #6b4300; }
td.complet { background: #e2f3e6; border: 1px solid #2f8a4a; color: #154f27; }
td.ok { color: #154f27; }
td.attente { color: #7a4d00; }
td.alerte { color: #9b1c1c; font-weight: bold; }
"""


def en_ligne(t):
    t = html.escape(t, quote=False)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<b>\1</b>", t)
    return t


def markdown_html(texte):
    """Markdown des explications → HTML : titres, paragraphes, listes, citations, tableaux, code."""
    sortie, lignes, i = [], texte.split("\n"), 0
    while i < len(lignes):
        l = lignes[i]
        if l.startswith("```"):
            bloc = []
            i += 1
            while i < len(lignes) and not lignes[i].startswith("```"):
                bloc.append(html.escape(lignes[i], quote=False))
                i += 1
            sortie.append('<table><tr><td class="code"><pre>' + "\n".join(bloc) + "</pre></td></tr></table>")
            i += 1
        elif re.match(r"#{1,3} ", l):
            n = len(l.split(" ")[0])
            sortie.append(f"<h{n}>{en_ligne(l[n + 1:])}</h{n}>")
            i += 1
        elif l.startswith("|"):
            rangs = []
            while i < len(lignes) and lignes[i].startswith("|"):
                rangs.append([c.strip() for c in lignes[i].strip().strip("|").split("|")])
                i += 1
            corps = [r for r in rangs[1:] if not all(re.fullmatch(r":?-{3,}:?", c) for c in r)]
            # Largeurs : chaque colonne tient au moins son mot le plus long (≈ 1 % de page par
            # caractère, plafonné), le reste se partage selon la longueur des cellules.
            colonnes = [[r[k] if k < len(r) else "" for r in rangs[:1] + corps] for k in range(len(rangs[0]))]
            minimum = [min(28, max(4, max(len(m) for c in col for m in re.split(r"[\s/]+", c) if m) if any(col) else 4))
                       for col in colonnes]
            reste = [max(0, min(40, max(len(c) for c in col)) - m) for col, m in zip(colonnes, minimum)]
            libre = max(0, 100 - sum(minimum))
            largeurs = [m + (libre * r / sum(reste) if sum(reste) else 0) for m, r in zip(minimum, reste)]
            h = "".join(f'<th width="{round(100 * w / sum(largeurs))}%">{en_ligne(c)}</th>'
                        for c, w in zip(rangs[0], largeurs))
            b = "".join("<tr>" + "".join(f"<td>{en_ligne(c)}</td>" for c in r) + "</tr>" for r in corps)
            sortie.append(f"<table><tr>{h}</tr>{b}</table>")
        elif l.startswith(">"):
            bloc = []
            while i < len(lignes) and lignes[i].startswith(">"):
                bloc.append(en_ligne(lignes[i].lstrip(">").strip()))
                i += 1
            sortie.append('<table><tr><td class="cite">' + "<br>".join(bloc) + "</td></tr></table>")
        elif re.match(r"\d+\. ", l):
            items = []
            while i < len(lignes) and re.match(r"\d+\. ", lignes[i]):
                item = re.sub(r"^\d+\. ", "", lignes[i])
                items.append(f"<li>{en_ligne(item)}</li>")
                i += 1
            sortie.append("<ol>" + "".join(items) + "</ol>")
        elif re.match(r"\s*[-*] ", l):
            items = []
            while i < len(lignes) and re.match(r"\s*[-*] ", lignes[i]):
                item = re.sub(r"^\s*[-*] ", "", lignes[i])
                item = re.sub(r"^\[x\] ", "☑ ", item)
                items.append(f"<li>{en_ligne(item)}</li>")
                i += 1
            sortie.append("<ul>" + "".join(items) + "</ul>")
        elif not l.strip():
            i += 1
        else:
            bloc = []
            while (i < len(lignes) and lignes[i].strip() and not lignes[i].startswith(("|", ">", "```", "#"))
                   and not re.match(r"\s*[-*] |\d+\. ", lignes[i])):
                bloc.append(lignes[i].strip())
                i += 1
            sortie.append(f"<p>{en_ligne(' '.join(bloc))}</p>")
    return "\n".join(sortie)


def page(titre, corps):
    return (f'<html><head><meta charset="utf-8"><title>{html.escape(titre)}</title>'
            f"<style>{STYLE}</style></head><body>{corps}</body></html>")


class Rendu:
    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="cnda-depot-")
        self.outil = os.path.join(self.tmp, "html2pdf")
        r = subprocess.run(["swiftc", "-O", os.path.join(ICI, "html2pdf.swift"), "-o", self.outil],
                           capture_output=True, text=True)
        if r.returncode != 0:
            raise Anomalie(f"html2pdf : compilation impossible : {r.stderr[-400:]}")

    def pdf(self, contenu_html, sortie, pied):
        source = os.path.join(self.tmp, os.path.basename(sortie) + ".html")
        open(source, "w", encoding="utf-8").write(contenu_html)
        r = subprocess.run([self.outil, source, os.path.abspath(sortie), pied], capture_output=True, text=True)
        if r.returncode != 0 or not os.path.exists(sortie) or open(sortie, "rb").read(5) != b"%PDF-":
            raise Anomalie(f"{sortie} : PDF non produit ({r.stderr.strip()[-300:]})")


# --------------------------------------------------------------------------- aides


def resumer(reserves):
    """« cas 1 : RSP … non reçu », « cas 2 : RSP … non reçu » → une ligne : « RSP … non reçu : cas 1, 2 »."""
    groupes, autres = {}, []
    for r in reserves:
        m = re.fullmatch(r"cas (.+?) : (.+)", r)
        if m:
            groupes.setdefault(m.group(2), []).append(m.group(1))
        else:
            autres.append(r)
    return [f"{motif} — {len(cas)} cas : {', '.join(cas)}" for motif, cas in groupes.items()] + autres


def rejet_frontal(brut):
    """Date et heure du rejet lues dans le corps du message de service (DATE_REJET, HEURE_REJET)."""
    clair = corps_decode(brut)
    d = re.search(r"DATE_REJET=(\S+)", clair)
    h = re.search(r"HEURE_REJET=(\S+)", clair)
    return f"{d.group(1)} à {h.group(1)}" if d and h else None


# --------------------------------------------------------------------------- vérification

PIED = "HK INVEST — TSF 1.0 — dossier de pré-examen CNDA, facturation B2 Nouvelle Convention Taxis"


def journal_envoi(journaux, lot):
    """Journal local écrit au moment de l'envoi du lot (heure, code HTTP, reçu brut)."""
    trouves = [n for n in os.listdir(journaux)
               if n.endswith(f"_{lot}.log") and not n.startswith("preuve_smtp_")]
    if len(trouves) != 1:
        raise Anomalie(f"{lot} : {len(trouves)} journal(aux) d'envoi dans {journaux}")
    preuves = sorted(n for n in os.listdir(journaux) if n.startswith("preuve_smtp_") and n.endswith(f"_{lot}.log"))
    return os.path.join(journaux, trouves[0]), [os.path.join(journaux, n) for n in preuves]


def verifier(a):
    """Contrôle complet du dossier contre la base ; rend l'état, sans rien écrire."""
    dossier = os.path.expanduser(a.dossier)
    journaux = os.path.expanduser(a.journaux)
    projet = os.path.dirname(os.path.dirname(ICI))
    e = {"dossier": dossier}

    # 1. Plan : original intact, copie de travail lue ligne à ligne.
    plan_dir = os.path.join(dossier, "00_plan_de_tests")
    original = os.path.join(plan_dir, "original", PLAN_DEPOSE)
    attendue = open(os.path.join(plan_dir, "original", "SHA256.txt")).read().split()[0]
    if sha(original) != attendue:
        raise Anomalie("plan : l'original ne correspond plus à son empreinte")
    e["plan"] = next(os.path.join(plan_dir, n) for n in os.listdir(plan_dir) if n.endswith("(copie de travail).xlsx"))
    plan = lire_plan(e["plan"])

    # 2. Base : lots transmis, tentatives, retours.
    lots, tentatives, retours = lire_base(projet, a.societe)

    passants, non_passants, technique = [], [], []
    for l in plan:
        cas = l["A"]
        (non_passants if cas.startswith("NP") else technique if cas.lower().startswith("tech") else passants).append(l)
    if len(passants) != 24 or len(non_passants) != 3 or len(technique) != 1:
        raise Anomalie(f"plan : {len(passants)} cas passants, {len(non_passants)} non passants, "
                       f"{len(technique)} test technique — attendu 24, 3 et 1")

    # 3. Cas envoyés : plan ↔ base ↔ fichier ↔ preuve d'envoi.
    numeros_b2, lots_par_facture, cas_envoyes = {}, {}, []
    for l in passants + technique:
        cas, facture, lot = l["A"], l.get("D", ""), l.get("E", "")
        b = lots.get(lot)
        if not b:
            raise Anomalie(f"cas {cas} : lot « {lot} » absent de la base")
        if b["facture"] != facture:
            raise Anomalie(f"cas {cas} : le plan porte {facture}, la base {b['facture']} pour {lot}")
        if b["id_fichier"] != l.get("F"):
            raise Anomalie(f"cas {cas} : identifiant de fichier {l.get('F')} au plan, {b['id_fichier']} en base")
        envoi = instant(b["envoi"])
        if not envoi or paris(envoi, False) != l.get("G"):
            raise Anomalie(f"cas {cas} : date d'envoi {l.get('G')} au plan, {b['envoi']} en base")
        acceptees = [t for t in tentatives.get(lot, []) if t["statut"] == "accepte"]
        if len(acceptees) != 1:
            raise Anomalie(f"cas {cas} : {len(acceptees)} tentative(s) acceptée(s) en base pour {lot}")
        journal, relais = journal_envoi(journaux, lot)
        lots_par_facture[facture] = lot
        cas_envoyes.append(dict(l, cas=cas, facture=facture, lot=lot, base=b, envoi=envoi,
                                tentative=acceptees[0], journal=journal, relais=relais,
                                tech=cas.lower().startswith("tech")))

    for c in cas_envoyes:
        rep = os.path.join(dossier, "03_test_technique" if c["tech"] else "01_cas_passants", dossier_cas(c["cas"]))
        if c["tech"]:
            fichier = os.path.join(rep, "flux", c["base"]["fichier"])
            recs = enregistrements(fichier)
            if recs[0][5:19] != EMETTEUR_ALTERE:
                raise Anomalie(f"test technique : type 0 positions 6-19 = {recs[0][5:19]!r}")
            retabli = [recs[0][:5] + a.facturation.rjust(14, "0").encode() + recs[0][19:]] + recs[1:]
            if empreinte_en_base(retabli) != c["base"]["sha256"]:
                raise Anomalie("test technique : le flux diffère du fichier du lot hors zone émetteur")
            lisible = os.path.join(rep, "flux", c["base"]["fichier"] + ".lisible.txt")
            c["papier"] = []
        else:
            fichier = os.path.join(rep, "b2", c["base"]["fichier"])
            if not os.path.exists(fichier):
                raise Anomalie(f"cas {c['cas']} : {fichier} absent")
            recs = enregistrements(fichier)
            if empreinte_en_base(recs) != c["base"]["sha256"]:
                raise Anomalie(f"cas {c['cas']} : le fichier B2 n'est pas celui stocké en base")
            numeros_b2[numero_facture_b2(recs)] = c["lot"]
            lisible = os.path.join(dossier, "90_tracabilite_interne", dossier_cas(c["cas"]),
                                   c["base"]["fichier"] + ".lisible.txt")
            c["papier"] = []
            if "PAPIER" in c.get("H", "").upper():
                pdirs = os.path.join(rep, "papier")
                c["papier"] = sorted(n for n in os.listdir(pdirs) if n.endswith(".pdf")) if os.path.isdir(pdirs) else []
                if f"{dossier_cas(c['cas'])}_606b_volet_organisme.pdf" not in c["papier"]:
                    raise Anomalie(f"cas {c['cas']} : volet 606b destiné à l'organisme absent")
                for n in c["papier"]:
                    if open(os.path.join(pdirs, n), "rb").read(5) != b"%PDF-":
                        raise Anomalie(f"cas {c['cas']} : {n} n'est pas un PDF")
        # Version lisible (un enregistrement par ligne) : elle doit redonner le fichier transmis.
        if os.path.exists(lisible):
            lignes = open(lisible, "rb").read().rstrip(b"\n").split(b"\n")
            if lignes != recs:
                raise Anomalie(f"cas {c['cas']} : la version lisible ne correspond pas au fichier transmis")
        else:
            lisible = None
        if c["tentative"]["sha256"] != empreinte_en_base(recs):
            raise Anomalie(f"cas {c['cas']} : l'empreinte de la tentative d'envoi n'est pas celle du fichier du dossier")
        c.update(rep=rep, fichier_local=fichier, lisible=lisible, enregistrements=len(recs))

    # 4. Retours : rattachement, RSP par cas.
    rattaches, orphelins = rattacher(retours, lots_par_facture, numeros_b2)
    tech = next(c for c in cas_envoyes if c["tech"])
    for c in cas_envoyes:
        c["retours"] = [r for r in rattaches if r["lot"] == c["lot"]]
        for r in c["retours"]:
            if hashlib.sha256((r.get("content") or "").encode("utf-8")).hexdigest() != r["sha256"]:
                raise Anomalie(f"retour {r['id']} : le brut ne correspond plus à son empreinte")
    service_tech = [r for r in tech["retours"] if r["kind"] == "message_service" and r["reference"] == "2111"]
    if not service_tech:
        raise Anomalie("test technique : message de service 2111 absent de la base")
    brut_tech = os.path.join(tech["rep"], "retour")
    bruts = [n for n in os.listdir(brut_tech) if not n.startswith(".")]
    if len(bruts) != 1 or sha(os.path.join(brut_tech, bruts[0])) != service_tech[0]["sha256"]:
        raise Anomalie("test technique : le brut du 2111 du dossier n'est pas celui de la base")
    tech.update(brut=os.path.join(brut_tech, bruts[0]), service=service_tech[0])

    reserves = []
    for c in cas_envoyes:
        if c["tech"]:
            continue
        c["r531"] = [r for r in c["retours"] if r["kind"] == "rsp" and r["reference"] == "531"]
        c["r900"] = [r for r in c["retours"] if r["kind"] == "rsp" and r["reference"] == "900"]
        c["autres"] = [r for r in c["retours"] if r not in c["r531"] + c["r900"]]
        if c["r900"]:
            c["etat"] = "À CORRIGER — RSP 900 reçu"
            reserves.append(f"cas {c['cas']} : RSP 900 reçu — la facture est à corriger par un lot neuf")
        elif c["autres"]:
            c["etat"] = "À EXAMINER — retour inattendu"
            reserves.append(f"cas {c['cas']} : retour à examiner ({', '.join(r['kind'] for r in c['autres'])})")
        elif c["r531"]:
            c["etat"] = "terminé — RSP de paiement reçu"
        elif c["cas"] in HTP:
            c["etat"] = "HTP — aucun RSP attendu (confirmation CNDA du 23/10/2026)"
        else:
            c["etat"] = "envoyé — RSP en attente"
            reserves.append(f"cas {c['cas']} : RSP de paiement (531) non reçu")
    # Retours adressés à l'ancien n° de facturation 992521013 (remplacé par 992508762 : motif 0512) :
    # ils ne concernent aucune facture du plan, ils restent en base comme traçabilité.
    anciens = [r for r in orphelins if "00000992521013" in (r.get("filename") or "")]
    orphelins = [r for r in orphelins if r not in anciens]
    for r in orphelins:
        reserves.append(f"retour {r['kind']} {r['reference'] or ''} relevé le {r['recu'][:16]} UTC sans rattachement")

    # 5. Cas non passants, test technique, sécurisation : explications et captures.
    e["np"] = [(l, os.path.join(dossier, "02_cas_non_passants", dossier_cas(l["A"]))) for l in non_passants]
    for _, rep in e["np"]:
        captures_listees(os.path.join(rep, "explication.md"), rep)
    captures_listees(os.path.join(tech["rep"], "explication.md"), tech["rep"])
    e["secu"] = os.path.join(dossier, "04_securisation_donnees")
    captures_listees(os.path.join(e["secu"], "explication.md"), e["secu"])

    e.update(cas=cas_envoyes, tech=tech, orphelins=orphelins, reserves=reserves, complet=not reserves)
    return e


# --------------------------------------------------------------------------- écriture


def construire(a):
    e = verifier(a)
    complet, tech = e["complet"], e["tech"]
    passants = [c for c in e["cas"] if not c["tech"]]
    nom = NOM_FINAL if complet else NOM_TRAVAIL
    racine_sortie = os.path.expanduser(a.sortie)
    final = os.path.join(racine_sortie, nom)
    if complet and os.path.exists(final) and not a.remplacer:
        raise Anomalie(f"{final} existe déjà : --remplacer pour le reconstruire")
    os.makedirs(racine_sortie, exist_ok=True)
    attente = tempfile.mkdtemp(prefix=".construction-", dir=racine_sortie)
    cible = os.path.join(attente, nom)
    os.makedirs(cible)
    rendu = Rendu()
    genere = dt.datetime.now(dt.timezone.utc)

    def copier(source, relatif):
        dest = os.path.join(cible, relatif)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(source, dest)

    def ecrire(relatif, texte, bom=False):
        dest = os.path.join(cible, relatif)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, "w", encoding="utf-8-sig" if bom else "utf-8", newline="") as f:
            f.write(texte)

    def explication(source, relatif, titre):
        dest = os.path.join(cible, relatif)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        rendu.pdf(page(titre, markdown_html(open(source, encoding="utf-8").read())), dest, PIED)

    def brut_rsp(r, relatif):
        nom_brut = f"{r['recu'][:19].replace(':', '').replace(' ', 'T')}_{r['sha256'][:12]}_" \
                   + re.sub(r"[^A-Za-z0-9._-]", "_", r.get("filename") or r["kind"])
        dest = os.path.join(cible, relatif, nom_brut)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, "w", encoding="utf-8", newline="") as f:
            f.write(r["content"])
        return nom_brut

    # 01 — plan.
    copier(e["plan"], f"01_Plan_de_tests/{PLAN_DEPOSE}")

    # 02 — cas passants : B2 transmis, 606b, preuve d'envoi.
    for c in passants:
        d = f"02_Cas_passants/{dossier_cas(c['cas'])}"
        copier(c["fichier_local"], f"{d}/{c['base']['fichier']}")
        for n in c["papier"]:
            copier(os.path.join(c["rep"], "papier", n), f"{d}/{n}")
        copier(c["journal"], f"{d}/preuve_envoi/journal_envoi_{c['lot']}.log")
        for preuve in c["relais"]:
            copier(preuve, f"{d}/preuve_envoi/{os.path.basename(preuve)}")

    # 03 — cas non passants.
    for l, rep in e["np"]:
        code = dossier_cas(l["A"])
        explication(os.path.join(rep, "explication.md"), f"03_Cas_non_passants/{code}/{code}_explication.pdf", code)
        for n in sorted(os.listdir(os.path.join(rep, "captures"))):
            if not n.startswith("."):
                copier(os.path.join(rep, "captures", n), f"03_Cas_non_passants/{code}/captures/{n}")

    # 04 — test technique.
    t = "04_Test_technique/TECH1"
    explication(os.path.join(tech["rep"], "explication.md"), f"{t}/TECH1_explication.pdf", "Test technique 1")
    copier(tech["fichier_local"], f"{t}/flux/{tech['base']['fichier']}")
    copier(tech["journal"], f"{t}/preuve_envoi/journal_envoi_{tech['lot']}.log")
    for preuve in tech["relais"]:
        copier(preuve, f"{t}/preuve_envoi/{os.path.basename(preuve)}")
    copier(tech["brut"], f"{t}/retour/{os.path.basename(tech['brut'])}")
    for n in sorted(os.listdir(os.path.join(tech["rep"], "captures"))):
        if not n.startswith("."):
            copier(os.path.join(tech["rep"], "captures", n), f"{t}/captures/{n}")

    # 05 — RSP : reçus (bruts, tels que relevés) et, tant qu'il en manque, la liste d'attente.
    dossier_rsp = "05_RSP_recus" if complet else "05_RSP_EN_ATTENTE"
    sous = "" if complet else "RSP_recus/"
    for c in passants:
        c["bruts_rsp"] = [(r, brut_rsp(r, f"{dossier_rsp}/{sous}{dossier_cas(c['cas'])}")) for r in c["retours"]]
    for r in e["orphelins"]:
        brut_rsp(r, f"{dossier_rsp}/{sous}NON_RATTACHES")
    if complet:
        ecrire(f"{dossier_rsp}/README_RSP.txt", texte_rsp(e, genere, complet))
    else:
        ecrire(f"{dossier_rsp}/README_RSP_EN_ATTENTE.txt", texte_rsp(e, genere, complet))

    # 06 — sécurisation des données.
    s = "06_Securisation_des_donnees"
    explication(os.path.join(e["secu"], "explication.md"), f"{s}/Securisation_explication.pdf",
                "Sécurisation des données")
    n_secu = 0
    for n in sorted(os.listdir(os.path.join(e["secu"], "captures"))):
        if not n.startswith("."):
            copier(os.path.join(e["secu"], "captures", n), f"{s}/captures/{n}")
            n_secu += 1

    # 07 — traçabilité interne utile.
    interne = os.path.join(e["dossier"], "90_tracabilite_interne")
    for c in e["cas"]:
        if c["lisible"]:
            copier(c["lisible"], f"07_Tracabilite_interne/b2_lisibles/{os.path.basename(c['lisible'])}")
        code = dossier_cas(c["cas"])
        papier = os.path.join(interne, code, "papier.md")
        if os.path.exists(papier):
            copier(papier, f"07_Tracabilite_interne/606b_provenance/{code}_606b_provenance.md")
        rep = os.path.join(interne, code)
        for n in sorted(os.listdir(rep)) if os.path.isdir(rep) else []:
            if n.endswith(".png"):
                copier(os.path.join(rep, n), f"07_Tracabilite_interne/captures_preparation/{n}")
    ecrire("07_Tracabilite_interne/Journal_des_envois.csv", csv_envois(e), bom=True)
    ecrire("07_Tracabilite_interne/README.txt", texte_tracabilite(e, genere))

    # 00 — synthèse.
    ecrire("00_Synthese/Tableau_de_synthese.csv", csv_synthese(e), bom=True)
    rendu.pdf(synthese(a, e, genere, n_secu, dossier_rsp), os.path.join(cible, "00_Synthese/Synthese_du_dossier.pdf"), PIED)

    # Empreintes, archive.
    fichiers = sorted(os.path.relpath(os.path.join(r, n), cible)
                      for r, _, ns in os.walk(cible) for n in ns if not n.startswith("."))
    with open(os.path.join(cible, "SHA256SUMS.txt"), "w", encoding="utf-8") as f:
        for rel in fichiers:
            f.write(f"{sha(os.path.join(cible, rel))}  {rel}\n")
    with zipfile.ZipFile(cible + ".zip", "w", zipfile.ZIP_DEFLATED) as z:
        for rel in fichiers + ["SHA256SUMS.txt"]:
            z.write(os.path.join(cible, rel), f"{nom}/{rel}")
    shutil.rmtree(rendu.tmp, ignore_errors=True)

    # Tout est écrit et vérifié : le paquet remplace le précédent de même nom.
    if os.path.isdir(final):
        shutil.rmtree(final)
    if os.path.exists(final + ".zip"):
        os.remove(final + ".zip")
    os.rename(cible, final)
    os.rename(cible + ".zip", final + ".zip")
    os.rmdir(attente)
    return final, final + ".zip", e, len(fichiers) + 1


# --------------------------------------------------------------------------- contenus


def etat_rsp(c):
    morceaux = [f"531 relevé le {paris(instant(r['recu']))}" for r in c.get("r531", [])]
    morceaux += [f"900 relevé le {paris(instant(r['recu']))}" for r in c.get("r900", [])]
    morceaux += [f"{r['kind']} {r['reference'] or ''} relevé le {paris(instant(r['recu']))}" for r in c.get("autres", [])]
    return " ; ".join(morceaux) or "non reçu"


def csv_ligne(valeurs):
    return ";".join('"' + str(v).replace('"', '""') + '"' for v in valeurs) + "\r\n"


def csv_synthese(e):
    entete = ["Cas", "Retenu examen", "Facture", "Lot", "ID fichier", "Fichier B2", "Enregistrements",
              "SHA-256 fichier transmis", "Transmis le (UTC)", "Transmis le (Paris)", "Sujet SMTP",
              "Remise au relais", "Pièces", "RSP attendu", "RSP reçu", "État"]
    lignes = [csv_ligne(entete)]
    for c in e["cas"]:
        if c["tech"]:
            continue
        lignes.append(csv_ligne([
            c["cas"], c.get("J", ""), c["facture"], c["lot"], c["base"]["id_fichier"], c["base"]["fichier"],
            c["enregistrements"], sha(c["fichier_local"]), c["envoi"].strftime("%d/%m/%Y %H:%M:%S"),
            paris(c["envoi"]), c["tentative"]["sujet"], c["tentative"]["relais"],
            " + ".join([c["base"]["fichier"]] + c["papier"]), "531 (paiement)", etat_rsp(c), c["etat"]]))
    for l, _ in e["np"]:
        facture = {"NP 01": "F-2026-012 (brouillon)", "NP 03": "F-2026-013 (brouillon)"}.get(l["A"], "aucune")
        lignes.append(csv_ligne([l["A"], l.get("J", ""), facture, "", "", "", "", "", "", "", "", "",
                                 "explication PDF + 2 copies d'écran", "aucun (aucun flux)", "sans objet",
                                 "terminé — facturation bloquée par le logiciel"]))
    t = e["tech"]
    lignes.append(csv_ligne([
        t["cas"], t.get("J", ""), t["facture"], t["lot"], t["base"]["id_fichier"], t["base"]["fichier"],
        t["enregistrements"], sha(t["fichier_local"]), t["envoi"].strftime("%d/%m/%Y %H:%M:%S"), paris(t["envoi"]),
        t["tentative"]["sujet"], t["tentative"]["relais"], "flux, message de service brut, explication PDF, 2 copies d'écran",
        "message de service 2111", f"2111 émis par le Frontal le {rejet_frontal(t['service']['content'])}, "
        f"relevé le {paris(instant(t['service']['recu']))}", "terminé — 2111 reçu et intégré"]))
    return "".join(lignes)


def csv_envois(e):
    entete = ["Lot", "Facture", "Cas", "Fichier", "SHA-256 en base (un enregistrement par ligne)",
              "SHA-256 fichier transmis", "Tentative", "Statut de la tentative", "Sujet SMTP", "Compostage",
              "Remise au relais", "Transmis le (UTC)", "Statut du lot", "Journal local"]
    lignes = [csv_ligne(entete)]
    for c in sorted(e["cas"], key=lambda c: c["lot"]):
        t = c["tentative"]
        lignes.append(csv_ligne([
            c["lot"], c["facture"], c["cas"], c["base"]["fichier"], c["base"]["sha256"], sha(c["fichier_local"]),
            t["tentative"], t["statut"], t["sujet"], t["compostage"], t["relais"],
            c["envoi"].strftime("%d/%m/%Y %H:%M:%S"), c["base"]["statut"], os.path.basename(c["journal"])]))
    return "".join(lignes)


def texte_rsp(e, genere, complet):
    passants = [c for c in e["cas"] if not c["tech"]]
    recus = [c for c in passants if c["r531"]]
    attente = [c for c in passants if not c["retours"]]
    anomalies = [c for c in passants if c["r900"] or c["autres"]]
    fin_delai = max(c["envoi"] for c in passants)
    lignes = []
    titre = "RSP REÇUS" if complet else "RSP EN ATTENTE"
    lignes += [f"DOSSIER DE PRÉ-EXAMEN CNDA — {titre}",
               "HK INVEST — TSF 1.0 — N° de facturation de test 992521013 — Facturation B2 Nouvelle Convention Taxis",
               f"État établi le {paris(genere)} (heure de Paris), d'après les retours relevés dans la BAL",
               "992521013@b2.investhk.fr et enregistrés par TSF.", ""]
    lignes += ["Le cahier de tests (p. 6) et le volet technique (§ 2.1) exigent un RSP de paiement",
               "(NOEMIE 531) pour chaque flux transmis avant le dépôt de la demande de conformité.",
               "Délai annoncé : 48 h ouvrées après l'émission.", "",
               f"RSP attendus : {len(passants)} (un par cas passant, régime 01)",
               f"RSP de paiement reçus : {len(recus)}",
               f"RSP en attente : {len(attente)}",
               f"Retours à examiner (900, retour inattendu) : {len(anomalies)}",
               f"Retours non rattachés : {len(e['orphelins'])}", "",
               "Aucun RSP n'est simulé, reconstitué ni anticipé dans ce dossier : seuls figurent les",
               "retours réellement reçus, dans leur forme brute, sous leur empreinte SHA-256.", "",
               "Sans RSP attendu :",
               "  - Tech 1 (F-2026-014, LOT-2026-012) : son retour est le message de service 2111, reçu",
               "    et intégré (voir 04_Test_technique) ; un flux rejeté globalement ne produit pas de RSP.",
               "  - NP 01, NP 02, NP 03 : aucun flux transmis.", ""]

    def tableau(cas, colonne):
        largeurs = [7, 11, 13, 26, 20, 40]
        entete = ["Cas", "Facture", "Lot", "Fichier B2", "Transmis (Paris)", colonne]
        sortie = ["  " + "  ".join(h.ljust(w) for h, w in zip(entete, largeurs)),
                  "  " + "  ".join("-" * w for w in largeurs)]
        for c in cas:
            v = [c["cas"], c["facture"], c["lot"], c["base"]["fichier"], paris(c["envoi"]),
                 etat_rsp(c) if c["retours"] else "531 attendu — non reçu"]
            sortie.append("  " + "  ".join(str(x).ljust(w) for x, w in zip(v, largeurs)).rstrip())
        return sortie

    if attente:
        lignes += [f"CAS DONT LE RSP N'EST PAS ENCORE REÇU ({len(attente)})", ""] + tableau(attente, "RSP") + [""]
    if anomalies:
        lignes += [f"RETOURS À EXAMINER ({len(anomalies)}) — la facture doit être mise en cohérence avec le",
                   "résultat attendu par un lot neuf (plan, « Mode opératoire »)", ""] + tableau(anomalies, "Retour") + [""]
    if e["orphelins"]:
        lignes += ["RETOURS NON RATTACHÉS (bruts dans NON_RATTACHES/)", ""]
        lignes += [f"  {r['kind']} {r['reference'] or ''} relevé le {paris(instant(r['recu']))} — {r['sha256']}"
                   for r in e["orphelins"]] + [""]
    if recus:
        dossier = "" if complet else "RSP_recus/"
        lignes += [f"RSP DE PAIEMENT REÇUS ({len(recus)}) — bruts dans {dossier}CASxx/", ""] + tableau(recus, "RSP") + [""]
    if not complet:
        lignes += ["À RÉCEPTION DES RSP",
                   "  1. La relève automatique de la BAL enregistre chaque retour brut et le rattache à sa",
                   "     facture, à son lot et à son cas.",
                   "  2. python3 supabase/scripts/cnda_depot.py refait le contrôle complet du dossier contre la base.",
                   "     Tant qu'un RSP manque, il reproduit ce dossier de travail, mis à jour.",
                   "  3. Quand chaque cas passant a son RSP 531, sans 900 ni retour en suspens, il produit",
                   "     HK_INVEST_TSF_PREEXAM_CNDA_FINAL.zip : les bruts passent dans 05_RSP_recus/, le tableau",
                   "     de synthèse est mis à jour, et ce fichier disparaît.",
                   "  4. En cas de RSP 900 : correction de la facture, lot neuf, mise à jour du plan, nouvel envoi",
                   "     après accord, puis attente de son RSP.", ""]
    lignes.append(f"Dernier envoi : {paris(fin_delai)} (heure de Paris). Flux conservés par le CNDA 90 jours "
                  f"(plan de tests) : dépôt avant le {paris(min(c['envoi'] for c in e['cas']) + dt.timedelta(days=90), False)}.")
    return "\r\n".join(lignes) + "\r\n"


def texte_tracabilite(e, genere):
    return "\r\n".join([
        "TRAÇABILITÉ INTERNE — HK INVEST, TSF 1.0, pré-examen CNDA Taxis",
        f"Établie le {paris(genere)} (heure de Paris). Pièces d'appui ; les preuves exigées par le CNDA sont",
        "dans les dossiers 01 à 06.",
        "",
        "Journal_des_envois.csv",
        "  Une ligne par lot transmis, lue en base au moment de la construction du dossier : fichier,",
        "  empreintes (en base, un enregistrement par ligne ; transmis, enregistrements bout à bout),",
        "  tentative acceptée, sujet SMTP, compostage, réponse du relais, date d'envoi, statut du lot.",
        "",
        "b2_lisibles/",
        "  Chaque fichier B2 transmis, un enregistrement de 128 caractères par ligne, pour la lecture.",
        "  Chacune a été contrôlée : remise bout à bout, elle redonne exactement le fichier transmis.",
        "",
        "606b_provenance/",
        "  Pour chaque 606b déposé : date et mode de production dans TSF, empreinte, contrôle contre le",
        "  document conservé par le serveur, relecture. Les chemins cités renvoient au dossier de travail.",
        "  Les 606b des cas 19 et 23 produits avant la correction du générateur, non conformes, ne sont",
        "  pas repris ici : ils restent hors de ce dossier, marqués NE PAS DÉPOSER.",
        "",
        "captures_preparation/",
        "  Copies d'écran prises pendant la préparation des premiers envois (cas 01 et 02), depuis",
        "  l'application TSF connectée au serveur réel. Non exigées par le CNDA.",
        "",
        "Les preuves d'envoi par cas (journal local écrit au moment de l'envoi, et pour le cas 01 le",
        "journal du relais montrant la remise au RSV) sont dans 02_Cas_passants/CASxx/preuve_envoi/ et",
        "04_Test_technique/TECH1/preuve_envoi/.",
        "",
    ])


def synthese(a, e, genere, n_secu, dossier_rsp):
    passants = [c for c in e["cas"] if not c["tech"]]
    tech = e["tech"]
    envois = [c["envoi"] for c in e["cas"]]
    recus = sum(1 for c in passants if c["r531"])
    if e["complet"]:
        bandeau = ('<table class="bandeau"><tr><td class="complet"><b>Dossier complet.</b> Un RSP de paiement '
                   f"(531) a été reçu pour chacun des {len(passants)} cas passants ; aucun message de service "
                   "en suspens, aucun rejet. Bruts dans 05_RSP_recus.</td></tr></table>")
    else:
        bandeau = ('<table class="bandeau"><tr><td class="provisoire"><b>DOSSIER DE TRAVAIL — RSP EN ATTENTE — '
                   f"NE PAS DÉPOSER.</b> {recus} RSP de paiement reçu(s) sur {len(passants)} attendus au "
                   f"{paris(genere)}. Le cahier de tests (p. 6) et le volet technique (§ 2.1) exigent un RSP de "
                   "paiement pour chaque flux avant le dépôt. Détail : 05_RSP_EN_ATTENTE/README_RSP_EN_ATTENTE.txt.<br>"
                   + "<br>".join("• " + html.escape(r) for r in resumer(e["reserves"]))
                   + "</td></tr></table>")

    def ligne(c):
        pieces = [c["base"]["fichier"]] + c["papier"]
        classe = {"terminé": "ok", "envoyé": "attente"}.get(c["etat"].split(" ")[0], "alerte")
        return (f"<tr><td><b>{html.escape(c['cas'])}</b></td><td>{c['facture']}</td><td>{c['lot']}</td>"
                f"<td>{c['base']['id_fichier']}</td><td>{paris(c['envoi'])}</td>"
                f"<td>{'<br>'.join(html.escape(p) for p in pieces)}</td><td>{html.escape(c.get('J', ''))}</td>"
                f'<td class="{classe}">{html.escape(etat_rsp(c) if c["retours"] else "en attente")}</td></tr>')

    np = {"NP 01": ("F-2026-012, restée en brouillon", "Validation refusée : trajets du 01/07/2025 non chaînés"),
          "NP 02": ("aucune facture créée", "Saisie refusée : refus du transport partagé en tiers payant"),
          "NP 03": ("F-2026-013, restée en brouillon", "Validation refusée : refus du partage avec 2 malades")}
    lignes_np = "".join(
        f"<tr><td><b>{l['A']}</b></td><td>{np.get(l['A'], ('', ''))[0]}</td><td>{np.get(l['A'], ('', ''))[1]}</td>"
        f"<td>03_Cas_non_passants/{dossier_cas(l['A'])}/ : explication PDF, 2 copies d'écran</td></tr>"
        for l, _ in e["np"])
    contenu_rsp = ("Les RSP bruts reçus, un dossier par cas, et README_RSP.txt." if e["complet"] else
                   "README_RSP_EN_ATTENTE.txt : chaque cas dont le RSP n'est pas encore reçu ; les RSP déjà reçus, "
                   "bruts, dans RSP_recus/.")
    corps = f"""
<h1>Dossier de pré-examen de conformité</h1>
<p class="meta">Facturation B2 — Nouvelle Convention Taxis, package v03.00.00 · Plan de tests personnalisé révision 6 ·
Synthèse établie le {paris(genere)} (heure de Paris)</p>
{bandeau}
<h2>Identification</h2>
<table>
<tr><th class="cle">Éditeur</th><td>HK INVEST</td></tr>
<tr><th class="cle">Logiciel</th><td>TSF, version 1.0 (zone message du type 000 : « TSF 1.0.0 »)</td></tr>
<tr><th class="cle">N° de facturation de test</th><td>{a.facturation}</td></tr>
<tr><th class="cle">SIRET de la structure du prescripteur</th><td>77777777201212</td></tr>
<tr><th class="cle">Flux</th><td>de 992521013@b2.investhk.fr à 01348@348.01.rss.fr — SMTP IRIS/B2, mode TEST, sans chiffrement
de transport (volet technique § 1.2.5) ; numéro d'agrément du type 6 (positions 61-72) : TESTCNDA0100 ;
une facture = un lot = un fichier.</td></tr>
<tr><th class="cle">Période d'émission</th><td>du {paris(min(envois))} au {paris(max(envois))} (heure de Paris) ;
conservation par le CNDA : 90 jours selon le plan de tests, soit jusqu'au {paris(min(envois) + dt.timedelta(days=90), False)}.</td></tr>
</table>
<h2>Contenu du dossier</h2>
<table>
<tr><th class="cle">Dossier</th><th>Contenu</th></tr>
<tr><td>00_Synthese</td><td>Cette synthèse et le tableau de synthèse des cas (CSV).</td></tr>
<tr><td>01_Plan_de_tests</td><td>Le plan de tests personnalisé Rev6, complété : n° de facturation, n° de facture, n° de lot, identifiant du fichier B2 et date d'envoi de chaque cas.</td></tr>
<tr><td>02_Cas_passants</td><td>Un dossier par cas : le fichier B2 tel que transmis (enregistrements de 128 octets bout à bout) ; pour les cas « B2 + PAPIER », le volet 606b destiné à l'organisme de paiement ; la preuve d'envoi.</td></tr>
<tr><td>03_Cas_non_passants</td><td>NP 01 à NP 03 : explication des contrôles du logiciel et copies d'écran des messages affichés. Aucun flux.</td></tr>
<tr><td>04_Test_technique</td><td>TECH1 : explication, flux transmis (émetteur remplacé par XXXXXXXXXXXXXX), preuve d'envoi, message de service 2111 brut, copies d'écran de sa récupération et de son intégration.</td></tr>
<tr><td>{dossier_rsp}</td><td>{contenu_rsp}</td></tr>
<tr><td>06_Securisation_des_donnees</td><td>Explication du mode de gestion des données tarifaires et {n_secu} copies d'écran.</td></tr>
<tr><td>07_Tracabilite_interne</td><td>Journal des envois, versions lisibles des fichiers B2, provenance des 606b, captures de préparation.</td></tr>
<tr><td>SHA256SUMS.txt</td><td>Empreinte SHA-256 de chaque pièce.</td></tr>
</table>
<h2>Cas passants</h2>
<table>
<tr><th width="6%">Cas</th><th width="11%">Facture</th><th width="13%">Lot</th><th width="5%">ID</th>
<th width="12%">Transmis le (Paris)</th><th width="29%">Pièces</th><th width="9%">Examen</th><th width="15%">RSP</th></tr>
{"".join(ligne(c) for c in passants)}
</table>
<h2>Cas non passants</h2>
<table><tr><th width="7%">Cas</th><th width="20%">Facture</th><th width="38%">Contrôle du logiciel</th>
<th width="35%">Pièces</th></tr>{lignes_np}</table>
<h2>Test technique</h2>
<table>
<tr><th width="7%">Cas</th><th width="11%">Facture</th><th width="13%">Lot</th><th width="5%">ID</th>
<th width="12%">Transmis le (Paris)</th><th width="52%">Retour</th></tr>
<tr><td><b>Tech 1</b></td><td>{tech['facture']}</td><td>{tech['lot']}</td><td>{tech['base']['id_fichier']}</td><td>{paris(tech['envoi'])}</td>
<td class="ok">Message de service 2111 (« T000 : numero emetteur non numerique »), émis par le Frontal le
{rejet_frontal(tech['service']['content']) or '?'} (heure de Paris), relevé le {paris(instant(tech['service']['recu']))},
rattaché au lot et intégré au logiciel</td></tr>
</table>
<h2>Sécurisation des données de facturation</h2>
<p>Cahier de tests p. 44 : chaque donnée du § 2.7 est expliquée et illustrée ; historique sur 27 mois et impossibilité
de modifier une donnée historisée compris. Voir 06_Securisation_des_donnees.</p>
<h2>Intégrité</h2>
<p>Chaque fichier B2 est, à l'octet près, le fichier transmis : son empreinte a été contrôlée contre celle enregistrée
au moment de l'envoi. Les copies d'écran proviennent de l'application TSF 1.0 connectée au serveur réel, sous la
société de test TAXIS CNDA ; aucune n'est retouchée. Aucun RSP n'est simulé : seuls figurent les retours réellement
reçus. Les empreintes de toutes les pièces figurent dans SHA256SUMS.txt.</p>
"""
    return page("Synthèse du dossier", corps)


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--dossier", default=os.environ.get("CNDA_DOSSIER", "~/Developer/tsf-hors-git/dossier-preexamen-cnda"))
    p.add_argument("--journaux", default=os.environ.get("CNDA_JOURNAL_DIR", "~/Developer/tsf-hors-git/cnda-envois"))
    p.add_argument("--sortie", default=os.environ.get("CNDA_DEPOT", "~/Developer/tsf-hors-git/depot-cnda"))
    p.add_argument("--societe", default="TAXIS CNDA")
    p.add_argument("--facturation", default="992521013")
    p.add_argument("--remplacer", action="store_true", help="reconstruire un dossier FINAL existant")
    a = p.parse_args()
    try:
        cible, archive, e, n = construire(a)
    except Anomalie as err:
        print(f"ANOMALIE — aucun dossier produit : {err}", file=sys.stderr)
        sys.exit(2)
    print(f"{'FINAL' if e['complet'] else 'EN ATTENTE DE RSP'} — {n} fichiers")
    print(f"  dossier : {cible}")
    print(f"  archive : {archive}  ({os.path.getsize(archive)} octets, SHA-256 {sha(archive)})")
    for r in resumer(e["reserves"]):
        print(f"  réserve : {r}")


if __name__ == "__main__":
    main()
