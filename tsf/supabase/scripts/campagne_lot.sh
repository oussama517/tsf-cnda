#!/usr/bin/env bash
# =============================================================================
# Un lot de campagne GIE, prêt pour l'aperçu : facture de recette, lot, fichier.
#
#   ./supabase/scripts/campagne_lot.sh --projet <réf.> --cas 03 [--titre "…"] \
#       [--tarifs-recette] [--essai]
#   ./supabase/scripts/campagne_lot.sh --projet <réf.> --reprendre <lot> --motif "…" [--essai]
#
#   --reprendre       après un message de service, reprend la facture du lot
#                     dans un lot neuf (repackage_batch : l'ancien passe
#                     « rejeté ») puis produit son fichier — rang neuf, le
#                     frontal refusant un rang déjà reçu ;
#   --tarifs-recette  charge d'abord le référentiel tarifaire de la recette CNDA
#                     (bloc « tariff_parameters » de supabase/seed.sql, valeurs
#                     d'exemple sourcées) ; sans lui, un projet sans seed chiffre
#                     les factures à zéro. Sans effet s'il est déjà présent.
#   --essai           fait tout, affiche le résultat, puis ANNULE : rien ne reste.
#
# Au premier lot, le référentiel FICTIF du cahier CNDA (chauffeur, véhicules,
# prescripteur, caisse, mutuelle, trois bénéficiaires) est créé dans la société
# de campagne. Puis, comme dans l'application : cnda_prepare_case(<cas>),
# transition_invoice(…, 'a_facturer'), create_transmission_batch, build_b2_file,
# b2_file_preflight.
#
# Tout se fait EN TANT QUE l'administrateur de la société de campagne, sous RLS,
# dans une seule transaction. Il faut la CLI connectée et liée au projet ;
# aucun mot de passe n'est demandé. AUCUN FLUX N'EST ENVOYÉ : l'envoi passe par
# campagne_envoi.sh, après aperçu.
# =============================================================================
set -euo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
usage() { sed -n '2,29p' "${BASH_SOURCE[0]}"; exit 1; }
echec() { printf '\nÉCHEC : %s\n' "$*" >&2; exit 1; }

PROJET="" CAS="" TITRE="" TARIFS=0 ESSAI=0 REPRENDRE="" MOTIF=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --projet) PROJET="$2"; shift 2 ;;
    --cas) CAS="$2"; shift 2 ;;
    --titre) TITRE="$2"; shift 2 ;;
    --reprendre) REPRENDRE="$2"; shift 2 ;;
    --motif) MOTIF="$2"; shift 2 ;;
    --tarifs-recette) TARIFS=1; shift ;;
    --essai) ESSAI=1; shift ;;
    *) usage ;;
  esac
done
[[ -n "$PROJET" ]] || usage
if [[ -n "$REPRENDRE" ]]; then
  [[ -z "$CAS" ]] || echec "--reprendre et --cas s'excluent : une reprise garde la facture du lot."
  [[ "$REPRENDRE" =~ ^[0-9a-f-]{36}$ ]] || echec "--reprendre attend l'identifiant du lot."
  [[ -n "$MOTIF" ]] || echec "--motif est requis : une reprise dit pourquoi."
else
  [[ -n "$CAS" ]] || usage
  MOTIF_CAS='^[0-9]{2}( ?[A-Za-z]+)?$'   # « 03 », « 15 Bis »
  [[ "$CAS" =~ $MOTIF_CAS ]] || echec "code de cas inattendu : « ${CAS} »."
  [[ -n "$TITRE" ]] || TITRE="Facture de test — campagne GIE VALID-PTV-001, cas ${CAS}"
fi
LIE="$(cat "${ICI}/.temp/project-ref" 2>/dev/null || true)"
[[ "$LIE" == "$PROJET" ]] || echec "la CLI est liée à « ${LIE:-aucun projet} », pas à « ${PROJET} » (supabase link)."

SQL="$(mktemp -t campagne_lot)"
trap 'rm -f "$SQL"' EXIT
litteral() { printf "'%s'" "${1//\'/\'\'}"; }

{
  echo "begin;"
  if [[ "$TARIFS" == "1" ]]; then
    # Le bloc du seed, tel quel : sa garde le rend sans effet s'il est déjà là.
    awk '/^do \$tariffs\$/,/^\$tariffs\$;/' "${ICI}/seed.sql"
  fi
  cat <<SQLTXT
-- L'administrateur de LA société de campagne : il doit y en avoir exactement un.
select set_config('request.jwt.claims', json_build_object('sub', (
  select case when count(*) = 1 then min(p.id::text) end
    from public.profiles p join public.companies c on c.id = p.company_id
   where p.role = 'admin' and c.b2_settings ? 'campagne'), 'role', 'authenticated')::text, true);
set local role authenticated;
do \$lot\$
declare
  c     uuid := app.current_company_id();
  v_inv public.invoices;
  v_bat public.transmission_batches;
begin
  if c is null then
    raise exception 'aucun administrateur unique de société de campagne : lancer campagne_amorcer.sh d''abord';
  end if;
  if not exists (select 1 from public.vehicles where company_id = c and registration = 'AD-001-EF') then
    -- Référentiel FICTIF du cahier de recette CNDA, repris de supabase/seed.sql.
    insert into public.drivers (company_id, first_name, last_name) values (c, 'Jean', 'MARTIN');
    insert into public.vehicles (company_id, registration, ads_number, is_tpmr, ads_insee, ads_department, ads_local_organisme)
    values (c, 'AD-001-EF', '381851', true,  '38185', '38', '381'),
           (c, 'AD-002-FG', '380531', true,  '38053', '38', '381'),
           (c, 'AD-003-GH', '385092', false, '38509', '38', '381'),
           (c, 'AD-005-IJ', '384853', false, '38485', '38', '381'),
           (c, 'BC-006-JK', '691234', false, '69123', '69', '691'),
           (c, 'CD-007-KL', '263625', false, '26362', '26', '261');
    insert into public.prescribers (company_id, first_name, last_name, am_number, rpps, specialty,
                                    structure_identifier, structure_identifier_kind)
    values (c, 'Alain', 'GENE', '991005000', '11111119910', '01', '77777777201212', 'siret');
    insert into public.health_funds (company_id, name, grand_regime, caisse, centre, department)
    values (c, 'CNDA TESTS', '01', '348', '9881', '38');
    insert into public.mutuals (company_id, name) values (c, 'C2S');
    insert into public.patients (company_id, first_name, last_name, city, record_status,
                                 nir, birth_date, birth_rank, address, postal_code,
                                 payment_center, am_grand_regime, am_caisse, am_centre,
                                 insurance_nature, rights_proof_kind)
    values (c, 'CINQUANTB', 'HOPITAL CNDA', 'CASTELNAU LE LEZ', 'complet', '179026322041703', date '1979-02-01', 1,
            '515, AV. G. FRECHE', '34170', 'CNDA TESTS', '01', '348', '9881', '10', '4'),
           (c, 'ONZE', 'HOPITAL CNDA', 'CASTELNAU LE LEZ', 'complet', '275122622007501', date '1975-12-21', 1,
            '515, CHE. DU MAS DE ROCHET', '34170', 'CNDA TESTS', '01', '348', '9881', '10', '4'),
           (c, 'DEUX', 'HOPITAL CNDA', 'CASTELNAU LE LEZ', 'complet', '274032622005622', date '1974-03-15', 1,
            '515, CHE. DU MAS DE ROCHET', '34170', 'CNDA TESTS', '01', '348', '9881', '30', '4');
  end if;
$(if [[ -n "$REPRENDRE" ]]; then cat <<REPRISE
  v_bat := public.repackage_batch($(litteral "$REPRENDRE")::uuid, $(litteral "$MOTIF"));
REPRISE
else cat <<NOUVEAU
  v_inv := public.cnda_prepare_case($(litteral "$CAS"), $(litteral "$TITRE"));
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
NOUVEAU
fi)
  perform public.build_b2_file(v_bat.id);
end
\$lot\$;
select json_build_object(
  'lot', b.id, 'numero', b.number,
  'facture', (select i.number || ' — ' || i.status || ' — ' || to_char(i.amount_cents / 100.0, 'FM999990.00') || ' €'
                from public.invoices i join public.transmission_batch_invoices l on l.invoice_id = i.id
               where l.batch_id = b.id limit 1),
  'fichier', f.filename, 'enregistrements', f.record_count,
  'type000', split_part(f.content, E'\n', 1),
  'type6', (select 'montant ' || app.b2_get(x, '6', 'montant_facture') || ', AMO ' || app.b2_get(x, '6', 'montant_amo')
                   || ', AMC ' || app.b2_get(x, '6', 'montant_amc')
              from unnest(string_to_array(f.content, E'\n')) x where left(x, 1) = '6' limit 1),
  'preflight', (select coalesce(json_agg(p.severity || ' ' || p.code || ' — ' || p.message), '[]'::json)
                  from public.b2_file_preflight(b.id) p),
  'tarifs', (select count(*) from public.tariff_parameters))
from public.transmission_batches b
join public.transmission_files f on f.batch_id = b.id
where b.company_id = app.current_company_id()
order by b.created_at desc limit 1;
SQLTXT
  if [[ "$ESSAI" == "1" ]]; then echo "rollback;"; else echo "commit;"; fi
} > "$SQL"

if [[ "$ESSAI" == "1" ]]; then
  echo "== ESSAI sur ${PROJET} : tout est fait puis annulé, rien ne reste"
else
  echo "== Lot de campagne sur ${PROJET} (${REPRENDRE:+reprise du lot }${REPRENDRE:-cas ${CAS}}) — rien n'est envoyé"
fi
supabase db query --linked -f "$SQL" </dev/null 2>/dev/null | python3 -c "$(cat <<'PY'
import sys, json
raw = sys.stdin.read()
try:
    d = json.loads(raw[raw.index("{"):])
except Exception:
    print(raw[:2000]); sys.exit(1)
if d.get("_tag") == "Error" or "error" in d:
    print("   ÉCHEC :", (d.get("error") or {}).get("message", d)); sys.exit(1)
rows = [r for r in d.get("rows", []) if isinstance(r, dict)]
r = next((v for row in rows for v in row.values() if isinstance(v, dict) and "lot" in v), None)
if r is None:
    print(raw[:2000]); sys.exit(1)
print("   lot          %s  (%s)" % (r["numero"], r["lot"]))
print("   facture      %s" % r["facture"])
print("   fichier      %s — %s enregistrements" % (r["fichier"], r["enregistrements"]))
print("   type 000     |%s|" % r["type000"])
print("   type 6       %s" % r["type6"])
print("   tarifs       %s paramètres" % r["tarifs"])
print("   contrôles avant envoi :")
for p in r["preflight"] or ["aucun constat"]:
    print("      " + p)
PY
)"
if [[ "$ESSAI" == "1" ]]; then echo "== Annulé : le projet est inchangé."; fi
