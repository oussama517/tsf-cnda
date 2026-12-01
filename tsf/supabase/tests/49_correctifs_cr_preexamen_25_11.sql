\echo '-- 49 : correctifs du CR de pré-examen CNDA du 25/11/2026'

-- Causes établies : T1 11-16 à blanc ; forfait Grande Ville déduit de la commune (Grenoble, Lyon) ;
-- coefficient à vide qui MAJORE le tarif km ; prix unitaire TMR = tarif TPMR ; nuit prioritaire
-- sur Dimanche/JF aux bornes samedi/dimanche ; contrôle FORFAIT-001 ; taux 55 pour les cas 17-20.
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_cas text;
  v_inv public.invoices;
  v_bat public.transmission_batches;
  r     record;
  n     int;
begin
  -- --- Cas 03 : Grenoble -> Bourgoin, 68 km, FX2 et KXN 64 km x 1,22 € ------------------------
  v_inv := public.cnda_prepare_case('03', 'Suite 49 — cas 03');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select substring(f.content from 11 for 6) as origine into r from public.b2_flow(v_bat.id) f where f.record_type = '1';
  assert r.origine = '      ', format('T1 11-16 doit être à blanc, lu « %s ».', r.origine);
  select f.content into r from public.b2_flow(v_bat.id) f where f.record_type = '4A';
  assert btrim(substring(r.content from 74 for 5)) = 'FX2' and substring(r.content from 96 for 7) = '0002800',
    format('Cas 03 : forfait FX2 à 28,00 € attendu, lu « %s ».', substring(r.content from 74 for 30));
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'KXN';
  assert substring(r.content from 96 for 7) = '0007808',
    format('Cas 03 : KXN 78,08 € attendu, lu « %s ».', substring(r.content from 96 for 7));

  -- --- Cas 04 : retour à vide (68 km >= 50) : tarif 1,22 x 1,5 = 1,83 x 64 km = 117,12 € --------
  v_inv := public.cnda_prepare_case('04', 'Suite 49 — cas 04');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'KXN';
  assert substring(r.content from 96 for 7) = '0011712',
    format('Cas 04 : KXN avec retour à vide 117,12 € attendu, lu « %s ».', substring(r.content from 96 for 7));

  -- --- Cas 05 : Bourgoin -> Valence, aucune grande ville : FX1 -------------------------------
  v_inv := public.cnda_prepare_case('05', 'Suite 49 — cas 05');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f where f.record_type = '4A';
  assert btrim(substring(r.content from 74 for 5)) = 'FX1',
    format('Cas 05 : forfait FX1 attendu, lu « %s ».', substring(r.content from 74 for 5));

  -- --- Cas 15 : TMR, prix unitaire = tarif TPMR, quantité = 3 trajets ------------------------
  v_inv := public.cnda_prepare_case('15', 'Suite 49 — cas 15');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'TMR';
  assert substring(r.content from 79 for 2) = '03' and substring(r.content from 89 for 7) = '0003000'
     and substring(r.content from 96 for 7) = '0009000',
    format('Cas 15 : TMR quantité 03, PU 0003000, base 0009000 attendus, lu « %s ».', substring(r.content from 74 for 55));

  -- --- Cas 22 : samedi 19 h 50 et dimanche 07 h 00 sont « nuit » ------------------------------
  v_inv := public.cnda_prepare_case('22', 'Suite 49 — cas 22');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'NXN';
  assert r.content is not null and substring(r.content from 79 for 2) = '02',
    'Cas 22 : le traceur NXN (2 trajets de nuit) doit être présent.';
  select f.content into r from public.b2_flow(v_bat.id) f
   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'NXF';
  assert r.content is not null and substring(r.content from 79 for 2) = '02',
    format('Cas 22 : NXF quantité 02 attendue, lu « %s ».', substring(r.content from 79 for 2));

  -- --- Cas 17 : HTP, taux 55 (Annexe 30 « TP contre TP ») ------------------------------------
  v_inv := public.cnda_prepare_case('17', 'Suite 49 — cas 17');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  select f.content into r from public.b2_flow(v_bat.id) f where f.record_type = '4A';
  assert substring(r.content from 103 for 3) = '055' and btrim(substring(r.content from 74 for 5)) = 'FX2',
    format('Cas 17 : taux 055 et FX2 attendus, lu « %s ».', substring(r.content from 74 for 34));

  -- --- NP 01 : FX1 et FX2 ne coexistent pas dans une facture (FORFAIT-001) -------------------
  v_inv := public.cnda_prepare_case('NP 01', 'Suite 49 — NP 01');
  assert exists (select 1 from public.b2_invoice_readiness(v_inv.id) rd
                  where rd.code = 'invoice.mixed_forfait' and rd.severity = 'error'),
    'NP 01 doit être bloqué par le contrôle FORFAIT-001 (forfaits FX1 et FX2 mêlés).';
  -- Le cas 16, dont tous les trajets partent ou arrivent en grande ville, ne l'est pas.
  v_inv := public.cnda_prepare_case('16', 'Suite 49 — cas 16');
  assert not exists (select 1 from public.b2_invoice_readiness(v_inv.id) rd where rd.code = 'invoice.mixed_forfait'),
    'Cas 16 : tous les trajets sont en grande ville, pas de forfait mixte.';
end
$$;

reset role;
rollback;

\echo '   ok'
