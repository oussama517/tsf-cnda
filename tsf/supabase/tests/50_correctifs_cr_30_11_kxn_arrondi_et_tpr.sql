\echo '-- 50 : correctifs du CR de pré-examen CNDA du 30/11/2026 (KXN arrondi du prix unitaire, TPR)'

-- Causes établies : le coefficient à vide puis la majoration nuit / dimanche / jour férié s'appliquent
-- au prix unitaire du km, arrondi au centime à chaque étape, avant multiplication par les km
-- facturables ; le traceur TPR est unique (quantité 1, base 0,02 €), le nombre de trajets passe par
-- le dénombrement.
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

-- ---------------------------------------------------------------------------
-- 1. La règle, éprouvée sur les valeurs de l'Annexe 30 (tarif km 1,08 € Loire, 1,07 € Rhône,
--    4 km couverts par le forfait). net = round(km facturables x prix unitaire x (1 - abattement)).
-- ---------------------------------------------------------------------------
do $$
begin
  -- Cas 4 : 63 km, retour à vide >= 50 km, jour.
  assert round(59 * app.km_unit_price_cents(108, 0.5, 0)) = 9558, 'Annexe 30 cas 4 : KXN 95,58 attendu.';
  -- Cas 8 : 43 km, nuit.
  assert round(39 * app.km_unit_price_cents(108, 0, 0.5)) = 6318, 'Annexe 30 cas 8 : KXN 63,18 attendu.';
  -- Cas 9 : 43 km, retour à vide < 50 km, férié : 1,08 x 1,25 = 1,35 puis x 1,5 = 2,025 -> 2,03.
  assert app.km_unit_price_cents(108, 0.25, 0.5) = 203, 'Annexe 30 cas 9 : prix unitaire 2,03 attendu.';
  assert round(39 * app.km_unit_price_cents(108, 0.25, 0.5)) = 7917, 'Annexe 30 cas 9 : KXN 79,17 attendu.';
  -- Cas 11 : 63 km, retour à vide, 4 malades (abattement 37 %), jour : 1,07 x 1,5 = 1,605 -> 1,61.
  assert round(59 * app.km_unit_price_cents(107, 0.5, 0) * (1 - 0.37)) = 5984, 'Annexe 30 cas 11 : KXN 59,84 attendu.';
  -- Cas 13 : 43 km, nuit, 3 malades (35 %), retour à vide < 50 km.
  assert round(39 * app.km_unit_price_cents(108, 0.25, 0.5) * (1 - 0.35)) = 5146, 'Annexe 30 cas 13 : KXN 51,46 attendu.';
  -- Cas 14 : 63 km, férié, 4 malades en trajet seul >= seuil (5 %), retour à vide >= 50 km.
  assert app.km_unit_price_cents(107, 0.5, 0.5) = 242, 'Annexe 30 cas 14 : prix unitaire 2,42 attendu.';
  assert round(59 * app.km_unit_price_cents(107, 0.5, 0.5) * (1 - 0.05)) = 13564, 'Annexe 30 cas 14 : KXN 135,64 attendu.';
  -- Sans coefficient ni majoration, le prix unitaire est le tarif de base.
  assert app.km_unit_price_cents(122, 0, 0) = 122, 'Le tarif de base doit rester inchangé.';
  assert app.km_unit_price_cents(122, null, null) = 122, 'Coefficient et majoration nuls = tarif de base.';
end
$$;

-- ---------------------------------------------------------------------------
-- 2. Les flux des sept cas KO du CR (tarif km Isère 1,22 €, 4 km couverts par le forfait), avec les
--    indicateurs par trajet de l'Annexe 30 (migration 20261201100000 : cas 15, 16 et 19).
-- ---------------------------------------------------------------------------
do $$
declare
  v_cas  text;
  v_inv  public.invoices;
  v_bat  public.transmission_batches;
  r      record;
  v_attendu text;
begin
  for v_cas, v_attendu in
    select * from (values ('09', '0033275'), ('13', '0021629'), ('14', '0026648'),
                          ('15', '0046702'), ('16', '0085191'), ('18', '0016775'), ('19', '0027938')) t(c, k)
  loop
    v_inv := public.cnda_prepare_case(v_cas, 'Suite 50 — cas ' || v_cas);
    perform public.transition_invoice(v_inv.id, 'a_facturer');
    v_bat := public.create_transmission_batch(array[v_inv.id]);
    select f.content into r from public.b2_flow(v_bat.id) f
     where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'KXN';
    assert substring(r.content from 89 for 7) = v_attendu and substring(r.content from 96 for 7) = v_attendu,
      format('Cas %s : KXN prix unitaire et base %s attendus, lus « %s » et « %s ».',
             v_cas, v_attendu, substring(r.content from 89 for 7), substring(r.content from 96 for 7));
  end loop;

  -- Les cas déjà OK au CR ne bougent pas : cas 03 (sans vide) et 04 (vide, jour).
  v_inv := public.cnda_prepare_case('03', 'Suite 50 — cas 03');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'KXN';
  assert substring(r.content from 96 for 7) = '0007808', 'Cas 03 : KXN 78,08 € inchangé attendu.';
  v_inv := public.cnda_prepare_case('04', 'Suite 50 — cas 04');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'KXN';
  assert substring(r.content from 96 for 7) = '0011712', 'Cas 04 : KXN 117,12 € inchangé attendu.';
end
$$;

-- ---------------------------------------------------------------------------
-- 3. Cas 19 (2 trajets) : TPR unique, quantité 01, dénombrement 02, prix unitaire et base 0,02 €
--    (Annexe 30, « TP CONTRE TP CAS 3 »). Les autres traceurs gardent quantité = n, base = 2 n.
-- ---------------------------------------------------------------------------
do $$
declare
  v_inv public.invoices;
  v_bat public.transmission_batches;
  r     record;
begin
  v_inv := public.cnda_prepare_case('19', 'Suite 50 — cas 19 TPR');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'TPR';
  assert substring(r.content from 79 for 2) = '01',
    format('Cas 19 : TPR quantité 01 attendue, lue « %s ».', substring(r.content from 79 for 2));
  assert substring(r.content from 87 for 2) = '02',
    format('Cas 19 : TPR dénombrement 02 (2 trajets) attendu, lu « %s ».', substring(r.content from 87 for 2));
  assert substring(r.content from 89 for 7) = '0000002' and substring(r.content from 96 for 7) = '0000002',
    format('Cas 19 : TPR prix unitaire et base 0000002 attendus, lus « %s » et « %s ».',
           substring(r.content from 89 for 7), substring(r.content from 96 for 7));
  assert (select count(*) from public.b2_flow(v_bat.id) f
           where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'TPR') = 1,
    'Cas 19 : un seul traceur TPR attendu.';
end
$$;

reset role;
rollback;

\echo '   ok'
