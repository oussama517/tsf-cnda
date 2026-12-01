-- =============================================================================
-- 20260918120000_cas_non_passants_bibliotheque
-- Les trois cas non passants du cahier entrent dans la bibliothèque de cas.
-- Rollback : supabase/rollback/20260918120000_cas_non_passants_bibliotheque.sql
--
-- POURQUOI
--
-- Le plan de tests Rev6 retient NP 01, NP 02 et NP 03 pour l'examen et réclame,
-- pour chacun, « les copies d'écran des messages d'erreur affichés à
-- l'utilisateur » (cahier de tests v03.00.00, p. 5). Ces messages existent
-- depuis 20260830170000_non_passing_controls ; encore faut-il SAISIR les cas
-- pour les voir. La bibliothèque ne portait que les cas passants.
--
-- Les trois cas y entrent sous le code du plan publié (« NP 01 »…), avec les
-- faits des pages 38 à 40 du cahier, relevés dans le dossier de pré-examen.
-- Ils suivent le même chemin que les cas passants : cnda_prepare_case()
-- compose cnda_case_draft() et upsert_b2_invoice_draft(), sans rien
-- contourner. C'est ce chemin qui doit les refuser :
--
--   NP 01 — le brouillon s'enregistre ; b2_invoice_readiness() signale
--           « transport.chain_broken » (patient déposé à Valence, repris à
--           Grenoble le même jour) et la validation est refusée ;
--   NP 02 — le brouillon lui-même est refusé : refus du transport partagé et
--           tiers payant AMO s'excluent (app.guard_shared_refusal) ;
--   NP 03 — le brouillon s'enregistre ; b2_invoice_readiness() signale
--           « transport.shared_refusal_conflict » (deux patients sur un trajet
--           dont le partage est refusé) et la validation est refusée.
--
-- Aucun flux B2 ne peut en sortir : un lot ne se forme que de factures
-- validées. Le test 45 le vérifie cas par cas.
--
-- Migration ADDITIVE : trois lignes insérées, aucune modifiée ; un cas déjà
-- présent sous le même code n'est pas écrasé.
-- =============================================================================

insert into public.cnda_case_library (case_code, label, note, scenario) values
  ('NP 01', 'Cas non passant — trajets du jour qui ne s''enchaînent pas',
   'Cas non passant : aucun flux attendu. Le patient est déposé à Valence à 11h16 et repris à Grenoble à 17h00 le même jour ; la validation doit être refusée.',
   '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:16", "distance_km": 125, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "17:00", "arrival": "18:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('NP 02', 'Cas non passant — refus du transport partagé en tiers payant',
   'Cas non passant : aucun flux attendu. Le refus du transport partagé fait tomber le tiers payant ; la saisie doit être refusée.',
   '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": true, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('NP 03', 'Cas non passant — partage refusé, deux malades',
   'Cas non passant : aucun flux attendu. Deux malades sur un trajet dont le partage est refusé ; la validation doit être refusée.',
   '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "HTP", "shared_transport_refused": true, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 2, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb)
on conflict (case_code) do nothing;

comment on table public.cnda_case_library is
  'Les faits des cas du cahier de test CNDA : les cas passants, et les cas non passants NP 01 à NP 03 que le logiciel doit refuser. Aucune facture n''en sort directement : cnda_case_draft() rend une saisie à relire, jamais un document.';
