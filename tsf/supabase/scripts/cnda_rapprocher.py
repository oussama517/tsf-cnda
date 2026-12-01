#!/usr/bin/env python3
"""Rapprochement des retours CNDA : chaque retour relevé → sa facture, son lot, son cas.

    python3 supabase/scripts/cnda_rapprocher.py [--dossier <preuves>] [--societe "TAXIS CNDA"]

Lecture seule en base ; écrit seulement dans le dossier de preuves, hors dépôt :
  · le brut de chaque retour dans 90_tracabilite_interne/CASxx/retours/, empreinte vérifiée ;
  · la colonne RSP du SUIVI.md et du README.md — « 531 … validé côté retour », « 900 …
    À CORRIGER », sans jamais effacer un 900 derrière un 531 arrivé ensuite.

Rattachement : lien posé par le serveur (In-Reply-To, identification de fichier) ; à défaut,
numéros de facture B2 (type 2, positions 27-35, ex. 002026015) cherchés tels quels dans le
brut décodé — aucune position devinée, les enregistrements NOEMIE n'étant pas spécifiés. Un
RSP peut regrouper plusieurs factures : il est alors rattaché à chacune.

Alerte (⚠), avec le corps décodé tel quel : tout 900, tout message de service hors 2111 du
test technique, tout retour non rattaché ou de nature inconnue. Les onze premiers flux
(LOT-2026-001 à 011), dont le prix unitaire du kilomètre est à 000000, sont repérés ★PU0.
"""
import argparse
import hashlib
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from cnda_depot import Anomalie, corps_decode, interroger  # noqa: E402

PU_ZERO = {f"LOT-2026-{n:03d}" for n in range(1, 12)}
EXAMEN = ("15", "15 Bis", "16", "19", "20", "22", "23")
PROJET = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def lire(societe):
    s = societe.replace("'", "''")
    retours = interroger(PROJET, f"""
        select r.id, r.kind, r.reference, r.filename, r.content, r.sha256,
               r.received_at::text as recu, b.number as lot, i.number as facture
        from public.return_files r
        join public.companies c on c.id = r.company_id
        left join public.transmission_batches b on b.id = r.batch_id
        left join public.invoices i on i.id = r.invoice_id
        where c.name = '{s}' order by r.received_at""")
    factures = interroger(PROJET, f"""
        select i.number, i.title, b.number as lot,
               substring(split_part(f.content, E'\\n',
                 (select min(n) from generate_series(1, 200) n
                  where left(split_part(f.content, E'\\n', n), 1) = '2'
                    and substring(split_part(f.content, E'\\n', n) from 36 for 1) <> 'E')) from 27 for 9) as b2
        from public.invoices i
        join public.companies c on c.id = i.company_id
        join public.transmission_batch_invoices bi on bi.invoice_id = i.id
        join public.transmission_batches b on b.id = bi.batch_id
        join public.transmission_files f on f.batch_id = b.id
        where c.name = '{s}'""")
    return retours, factures


def cas_de(titre):
    m = re.search(r"(?:Cas CNDA|CNDA cas)\s*(\d{2}(?:\s*Bis)?)", titre or "", re.IGNORECASE)
    return m.group(1).title() if m else ("Tech 1" if (titre or "").startswith("Test technique") else "?")


def contexte(clair, n):
    i = clair.find(n)
    return clair[max(0, i - 20):i + len(n) + 20].replace("\n", "⏎")


def marquer_suivi(dossier, cas, valeur):
    """Colonne RSP du tableau de suivi : le retour le plus récent du cas."""
    libelle = cas + (" ★" if cas in EXAMEN else "")
    for fichier in ("SUIVI.md", "README.md"):
        chemin = os.path.join(dossier, fichier)
        if not os.path.exists(chemin):
            continue
        lignes = open(chemin, encoding="utf-8").read().split("\n")
        for i, l in enumerate(lignes):
            if l.startswith(f"| {libelle} |"):
                colonnes = l.split("|")
                colonnes[8] = f" {valeur} "
                lignes[i] = "|".join(colonnes)
        open(chemin, "w", encoding="utf-8").write("\n".join(lignes))


def montant_paye(clair, b2):
    """Montant payé (centimes) d'une facture dans le pied « 99005 » d'un RPCT, ou None."""
    m = re.search(rf"99005{re.escape(b2)}\s+\d{{8}}(\d{{11}})P", clair) if b2 else None
    return int(m.group(1)) if m else None


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--dossier", default=os.environ.get("CNDA_DOSSIER", "~/Developer/tsf-hors-git/dossier-preexamen-cnda"))
    p.add_argument("--societe", default="TAXIS CNDA")
    a = p.parse_args()
    dossier = os.path.expanduser(a.dossier)
    try:
        retours, factures = lire(a.societe)
    except Anomalie as e:
        print(f"ANOMALIE : {e}", file=sys.stderr)
        sys.exit(2)
    par_numero = {f["number"]: f for f in factures}
    par_b2 = {f["b2"]: f for f in factures if f.get("b2")}

    rapport, alertes, historique = [], [], {}
    for r in retours:
        if r["kind"] == "message_service" and r["reference"] == "2111" and r.get("lot") == "LOT-2026-012":
            continue  # retour attendu du test technique, déjà intégré au dossier
        if hashlib.sha256(r["content"].encode("utf-8")).hexdigest() != r["sha256"]:
            print(f"ANOMALIE : le brut du retour {r['id']} ne correspond plus à son empreinte", file=sys.stderr)
            sys.exit(2)
        clair = corps_decode(r["content"])
        f = par_numero.get(r.get("facture") or "")
        cibles = [(f, "serveur (In-Reply-To / identification de fichier)")] if f else []
        # Un RPCT peut régler plusieurs factures : le lien du serveur n'en pose qu'une, on ajoute
        # toutes celles dont le n° B2 est cité dans le corps.
        deja = {c[0]["number"] for c in cibles}
        trouves = sorted(n for n in par_b2 if n in clair and par_b2[n]["number"] not in deja)
        groupe = f" — fichier groupé : {len(trouves) + len(cibles)} factures" if len(trouves) + len(cibles) > 1 else ""
        cibles += [(par_b2[n], f"n° de facture B2 {n} cité (« {contexte(clair, n)} »){groupe}") for n in trouves]
        alerte = (r["reference"] == "900") or r["kind"] != "rsp" or not cibles
        if not cibles:
            rapport.append(("?", "?", "?", r, "NON RATTACHÉ", True, False))
        for f, par in cibles:
            cas = cas_de(f["title"])
            rapport.append((cas, f["number"], f.get("lot") or "?", r, par, alerte, f.get("lot") in PU_ZERO))
            if cas in ("?", "Tech 1"):
                continue
            d = os.path.join(dossier, "90_tracabilite_interne", "CAS" + cas.replace(" Bis", "BIS"), "retours")
            os.makedirs(d, exist_ok=True)
            nom = f"{r['recu'][:19].replace(':', '').replace(' ', 'T')}_{r['sha256'][:12]}_{r['reference'] or r['kind']}"
            open(os.path.join(d, nom), "w", encoding="utf-8", newline="").write(r["content"])
            historique.setdefault(cas, []).append((r, montant_paye(clair, f.get("b2"))))
        if alerte:
            alertes.append((r, cibles, clair))

    dernier = {}
    for cas, evenements in historique.items():
        evenements.sort(key=lambda e: e[0]["recu"])
        r, montant = evenements[-1]
        recu = f"reçu {r['recu'][:16]} UTC"
        if r["reference"] == "531":
            paye = f" {montant / 100:.2f} €".replace(".", ",") if montant is not None else ""
            avant = [e[0]["recu"][:10] for e in evenements[:-1] if e[0]["reference"] == "900"]
            valeur = f"531 — paiement{paye}, {recu} — validé côté retour" + (
                f" (900 antérieur du {avant[-1]})" if avant else "")
        elif r["reference"] == "900":
            valeur = f"900 — REJET/SIGNALEMENT, {recu} — À CORRIGER"
        else:
            valeur = f"{r['kind']} {r['reference'] or ''}, {recu} — À EXAMINER"
        dernier[cas] = r
        marquer_suivi(dossier, cas, valeur)

    def remplace(r, cibles):
        """Un 900 est remplacé quand chacun de ses cas a reçu ensuite un 531."""
        return r["reference"] == "900" and bool(cibles) and all(
            dernier.get(cas_de(f["title"])) is not None
            and dernier[cas_de(f["title"])]["reference"] == "531"
            and dernier[cas_de(f["title"])]["recu"] > r["recu"] for f, _ in cibles)
    alertes = [(r, c, cl) for r, c, cl in alertes if not remplace(r, c)]

    for cas, facture, lot, r, par, alerte, pu0 in rapport:
        print(f"{'⚠ ' if alerte else '  '}{r['kind']:<16} {r['reference'] or '?':<5} cas {cas:<7} "
              f"{facture:<11} {lot:<13}{' ★PU0' if pu0 else '     '} — {par}")
    valides = sorted({c for c, _, _, r, _, _, _ in rapport if r["reference"] == "531" and c not in ("?", "Tech 1")})
    print(f"{len({r['id'] for _, _, _, r, _, _, _ in rapport})} retour(s) hors 2111, {len(rapport)} rattachement(s)")
    print(f"RSP 531 rattachés : {len(valides)}/24 — {', '.join(valides) or 'aucun'}")
    for r, cibles, clair in alertes:
        print("\n" + "=" * 78)
        print(f"⚠ À EXAMINER : {r['kind']} {r['reference'] or ''} — retour {r['id']} — relevé {r['recu'][:19]} UTC")
        for f, par in cibles:
            print(f"   cas {cas_de(f['title'])} · {f['number']} · {f.get('lot')} — {par}")
        print(f"   fichier {r['filename']} · SHA-256 {r['sha256']}")
        print("   --- corps décodé, tel quel ---")
        for ligne in clair.replace("\r\n", "\n").split("\n")[:80]:
            print("   " + ligne)


if __name__ == "__main__":
    main()
