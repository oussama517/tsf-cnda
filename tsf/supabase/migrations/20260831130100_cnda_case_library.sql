-- =============================================================================
-- 20260831130100_cnda_case_library
-- La bibliothèque des cas de pré-examen, et la séparation stricte des deux modes.
-- Rollback : supabase/rollback/20260831130100_cnda_case_library.sql
--
-- CE QUE CETTE BIBLIOTHÈQUE EST, ET CE QU'ELLE N'EST PAS
--
-- Elle contient les FAITS de chaque cas passant du cahier : bénéficiaire,
-- véhicule, trajets, dates, heures, distances, nombre de malades, suppléments,
-- péages, TPMR, hospitalisation, tiers payant. Rien d'autre.
--
-- Elle NE FABRIQUE AUCUNE FACTURE. `cnda_case_draft()` rend une charge utile de
-- SAISIE — exactement la forme qu'attend `upsert_b2_invoice_draft()` — et
-- s'arrête là. L'utilisateur relit, complète ce qui lui appartient (les
-- signatures, l'attestation du patient), et valide. Le calcul, le générateur B2
-- et les contrôles sont alors les mêmes qu'une saisie partie de zéro : il n'y a
-- pas de second chemin.
--
-- CE QUI RESTE À LA MAIN, DÉLIBÉRÉMENT
--
-- Ni signature de l'assuré, ni signature du transporteur, ni attestation de
-- transport ne figurent dans la bibliothèque. Ce sont des gestes, pas des
-- données : les préremplir reviendrait à attester à la place de quelqu'un.
-- `b2_invoice_readiness()` les réclamera, comme pour toute autre facture.
--
-- LES DEUX MODES
--
--   `preexamen` — la bibliothèque est lisible et injectable. Le cahier
--     l'autorise : seule la PHASE DE CONFORMITÉ impose la saisie en direct.
--   `examen` — `cnda_case_draft()` REFUSE. « Les factures doivent être saisies,
--     et non préparées à l'avance (hormis, éventuellement, les fiches patients
--     et prescripteurs), de façon à vérifier le bon fonctionnement des méthodes
--     de facturation, au plus proche des conditions réelles des utilisateurs
--     finaux. »
--
-- Le mode ne change RIEN d'autre. Même moteur tarifaire, même générateur B2,
-- mêmes contrôles : il ne ferme qu'une porte, celle du préremplissage.
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_type where typname = 'cnda_mode') then
    create type public.cnda_mode as enum ('preexamen', 'examen');
  end if;
end
$$;

alter table public.companies
  add column if not exists cnda_mode public.cnda_mode not null default 'preexamen';

comment on column public.companies.cnda_mode is
  'Phase CNDA en cours. En « examen », le préremplissage depuis la bibliothèque de cas est refusé : le cahier exige une saisie en conditions réelles.';

-- ---------------------------------------------------------------------------
-- La bibliothèque.
--
-- Elle n'appartient à AUCUNE société : ce sont les données du package CNDA, les
-- mêmes pour tout éditeur qui présente ce cahier. Même raisonnement que pour
-- `tariff_parameters` — écrite hors application, lisible par tous.
-- ---------------------------------------------------------------------------
create table if not exists public.cnda_case_library (
  case_code text primary key,
  label     text not null check (btrim(label) <> ''),
  -- Ce que la lecture du cahier laisse ouvert. Vide quand rien ne l'est.
  note      text not null default '',
  -- Les faits du cas, dans la forme que `cnda_case_draft()` traduit en saisie.
  scenario  jsonb not null,
  created_at timestamptz not null default now()
);

comment on table public.cnda_case_library is
  'Les faits des cas passants du cahier de test CNDA. Aucune facture n''en sort directement : cnda_case_draft() rend une saisie à relire, jamais un document.';

alter table public.cnda_case_library enable row level security;
revoke all on public.cnda_case_library from public, anon, authenticated;
grant select on public.cnda_case_library to authenticated;
grant all on public.cnda_case_library to service_role;

drop policy if exists cnda_case_library_read on public.cnda_case_library;
create policy cnda_case_library_read on public.cnda_case_library
  for select to authenticated using (true);

-- Un cas absent du plan de tests n'a rien à faire dans la bibliothèque, et un
-- cas de la bibliothèque qui n'y figurerait plus se remarquerait ainsi.
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'cnda_case_library_scenario_shape') then
    alter table public.cnda_case_library
      add constraint cnda_case_library_scenario_shape
      check (
        scenario ? 'beneficiary' and scenario ? 'vehicle'
        and scenario ? 'tiers_payant' and scenario ? 'transports'
        and jsonb_typeof(scenario -> 'transports') = 'array'
        and jsonb_array_length(scenario -> 'transports') > 0
      );
  end if;
end
$$;

delete from public.cnda_case_library;
insert into public.cnda_case_library (case_code, label, note, scenario) values
  ('01', 'Forfait seul, 2 km', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-003-GH", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38509", "origin_address": "38-La-Tour-Du-Pin", "destination_insee": "38401", "destination_address": "38-Saint-Jean-de-Soudain", "date": "2025-07-01", "departure": "10:00", "arrival": "10:05", "distance_km": 2, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('02', 'Sous le seuil des 4 km inclus', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-005-IJ", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38485", "origin_address": "38-Seyssinet-Pariset", "destination_insee": "38185", "destination_address": "38-Grenoble", "date": "2025-07-01", "departure": "10:00", "arrival": "10:09", "distance_km": 3, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('03', '68 km au tarif de l''Isère', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('04', 'Trajet lié à une hospitalisation, retour à vide', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('05', 'Supplément forfaitaire n° 01', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:51", "distance_km": 97, "passenger_count": 1, "supplements": ["01"], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('06', 'Péage', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:21", "distance_km": 125, "passenger_count": 1, "supplements": [], "toll_cents": 1520, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('07', 'Supplément TPMR', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:51", "distance_km": 97, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": true, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('08', 'Majoration de nuit', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "20:00", "arrival": "21:21", "distance_km": 125, "passenger_count": 1, "supplements": ["01"], "toll_cents": 1520, "is_tpmr": true, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('09', '14 juillet, jour férié', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-14", "departure": "10:00", "arrival": "11:21", "distance_km": 125, "passenger_count": 1, "supplements": ["01"], "toll_cents": 1520, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('10', 'Abattement, 2 malades', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:21", "distance_km": 125, "passenger_count": 2, "supplements": ["01"], "toll_cents": 760, "is_tpmr": true, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('11', '4 malades et deux suppléments', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "69123", "destination_address": "69-Lyon", "date": "2025-07-01", "departure": "10:00", "arrival": "11:16", "distance_km": 106, "passenger_count": 4, "supplements": ["01", "03"], "toll_cents": 340, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('12', '3 malades, trajet seul au-delà du seuil', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:21", "distance_km": 125, "passenger_count": 3, "supplements": ["01"], "toll_cents": 507, "is_tpmr": true, "empty_leg_hospitalisation": false, "is_solo_long_distance": true, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('13', 'Nuit, 3 malades, hospitalisation', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "38-Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "26-Valence", "date": "2025-07-01", "departure": "20:00", "arrival": "21:21", "distance_km": 125, "passenger_count": 3, "supplements": ["01"], "toll_cents": 507, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('14', 'Férié, 4 malades, deux suppléments', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "69123", "destination_address": "69-Lyon", "date": "2025-07-14", "departure": "10:00", "arrival": "11:16", "distance_km": 106, "passenger_count": 4, "supplements": ["01", "03"], "toll_cents": 340, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": true, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('15', 'Trois trajets, C2S, tiers payant AMO et AMC', '', '{"beneficiary": "ONZE", "vehicle": "AD-002-FG", "tiers_payant": "TP_AMO_AMC", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38053", "origin_address": "179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "CH de Valence, Rue de la Gare, 26000 Valence", "date": "2025-07-01", "departure": "10:00", "arrival": "11:51", "distance_km": 97, "passenger_count": 1, "supplements": ["01"], "toll_cents": 0, "is_tpmr": true, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "26362", "origin_address": "CH de Valence, Rue de la Gare, 26000 Valence", "destination_insee": "38053", "destination_address": "179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu", "date": "2025-07-01", "departure": "20:00", "arrival": "21:21", "distance_km": 125, "passenger_count": 3, "supplements": ["01"], "toll_cents": 507, "is_tpmr": true, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38053", "origin_address": "179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu", "destination_insee": "26362", "destination_address": "CH de Valence, Rue de la Gare, 26000 Valence", "date": "2025-07-14", "departure": "10:00", "arrival": "11:21", "distance_km": 125, "passenger_count": 4, "supplements": ["01"], "toll_cents": 380, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": true, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('15 Bis', 'ADS de Valence : tarif de la Drôme, caisse 261', '', '{"beneficiary": "ONZE", "vehicle": "CD-007-KL", "tiers_payant": "TP_AMO_AMC", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "26362", "origin_address": "26-Valence", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:51", "distance_km": 97, "passenger_count": 1, "supplements": ["01"], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('16', 'Cinq trajets, assurance maternité', 'Maternité : la prise en charge à 100 % est une LECTURE — DPG du 01/02/2025, trajets au sixième mois. Le code d''exonération reste à confirmer.', '{"beneficiary": "DEUX", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "30", "coverage_rate": 100, "maternity_date": "2025-02-01", "transports": [{"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "69123", "destination_address": "Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon", "date": "2025-07-01", "departure": "10:00", "arrival": "11:16", "distance_km": 106, "passenger_count": 2, "supplements": [], "toll_cents": 680, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": true, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "69123", "origin_address": "Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon", "destination_insee": "38185", "destination_address": "3 Rue de la Liberté, 38000 Grenoble", "date": "2025-07-14", "departure": "10:00", "arrival": "11:16", "distance_km": 106, "passenger_count": 2, "supplements": ["01", "03"], "toll_cents": 680, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "69123", "destination_address": "Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon", "date": "2025-07-14", "departure": "17:00", "arrival": "18:16", "distance_km": 106, "passenger_count": 2, "supplements": ["01", "03"], "toll_cents": 680, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "69123", "origin_address": "Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon", "destination_insee": "38185", "destination_address": "3 Rue de la Liberté, 38000 Grenoble", "date": "2025-07-15", "departure": "10:00", "arrival": "11:16", "distance_km": 106, "passenger_count": 4, "supplements": ["01", "03"], "toll_cents": 340, "is_tpmr": false, "empty_leg_hospitalisation": true, "is_solo_long_distance": true, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "69123", "destination_address": "Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon", "date": "2025-07-15", "departure": "20:00", "arrival": "21:51", "distance_km": 97, "passenger_count": 1, "supplements": ["01", "03"], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('17', 'Refus du transport partagé, hors tiers payant', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "HTP", "shared_transport_refused": true, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('18', 'Refus, nuit, péage, TPMR, supplément 02', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "HTP", "shared_transport_refused": true, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "20:00", "arrival": "20:45", "distance_km": 65, "passenger_count": 1, "supplements": ["02"], "toll_cents": 710, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('19', 'Deux trajets hors tiers payant, adresses complètes', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "HTP", "shared_transport_refused": true, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-01", "departure": "20:00", "arrival": "20:45", "distance_km": 65, "passenger_count": 1, "supplements": ["02"], "toll_cents": 710, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-14", "departure": "10:00", "arrival": "10:45", "distance_km": 65, "passenger_count": 1, "supplements": ["02"], "toll_cents": 710, "is_tpmr": true, "empty_leg_hospitalisation": true, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('20', 'Hors tiers payant sans refus du partage', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "HTP", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('21', 'C2S, tiers payant AMO et AMC', '', '{"beneficiary": "ONZE", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_AMC", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "38-Grenoble", "destination_insee": "38053", "destination_address": "38-Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "11:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('22', 'Quatre trajets : deux samedis soir, deux dimanches matin', '', '{"beneficiary": "ONZE", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_AMC", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-05", "departure": "19:00", "arrival": "20:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-12", "departure": "19:50", "arrival": "20:57", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-20", "departure": "07:00", "arrival": "08:07", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}, {"origin_insee": "38185", "origin_address": "3 Rue de la Liberté, 38000 Grenoble", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-27", "departure": "07:50", "arrival": "08:57", "distance_km": 68, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": null, "destination_finess": null, "grande_ville_eligible": false}]}'::jsonb),
  ('23', 'Établissement éligible au forfait Grande Ville', '', '{"beneficiary": "CINQUANTB", "vehicle": "AD-001-EF", "tiers_payant": "TP_AMO_SEUL", "shared_transport_refused": false, "insurance_nature": "10", "coverage_rate": 65, "maternity_date": null, "transports": [{"origin_insee": "69266", "origin_address": "Hôpital Fictif, 160 Rue Léon Blum, 69100 Villeurbanne", "destination_insee": "38053", "destination_address": "Rue de la Gare, 38300 Bourgoin-Jallieu", "date": "2025-07-01", "departure": "10:00", "arrival": "10:40", "distance_km": 44, "passenger_count": 1, "supplements": [], "toll_cents": 0, "is_tpmr": false, "empty_leg_hospitalisation": false, "is_solo_long_distance": false, "origin_finess": "690123456", "destination_finess": null, "grande_ville_eligible": true}]}'::jsonb);

-- ---------------------------------------------------------------------------
-- La traduction d'un cas en SAISIE.
--
-- Elle résout les références logiques de la bibliothèque — « le véhicule
-- AD-001-EF », « la bénéficiaire ONZE » — contre le référentiel de la société,
-- et rend la charge utile que le parcours de saisie affichera.
--
-- Elle n'écrit RIEN. Aucune facture, aucun trajet, aucune prescription : c'est
-- ce qui distingue un préremplissage d'une fabrication.
-- ---------------------------------------------------------------------------
create or replace function public.cnda_case_draft(p_case_code text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_comp     public.companies;
  v_case     public.cnda_case_library;
  v_scen     jsonb;
  v_patient  public.patients;
  v_vehicle  public.vehicles;
  v_driver   uuid;
  v_presc    uuid;
  v_fund     uuid;
  v_mutual   uuid;
  v_tp       text;
  v_trip     jsonb;
  v_trips    jsonb := '[]'::jsonb;
  v_rang     integer := 0;
  v_first    date;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  -- LA PORTE QUE LE MODE EXAMEN FERME.
  if v_comp.cnda_mode = 'examen' then
    raise exception 'pre-filled cases are refused during the conformity examination'
      using errcode = '23514', hint = 'cnda_exam_mode';
  end if;

  select * into v_case from public.cnda_case_library l
  where l.case_code = btrim(coalesce(p_case_code, ''));
  if not found then
    raise exception 'unknown CNDA case %', p_case_code
      using errcode = 'P0002', hint = 'unknown_case';
  end if;
  v_scen := v_case.scenario;

  -- --- Résolution contre le référentiel de la société ---------------------
  --
  -- Un référentiel incomplet doit se DIRE. Sans cela, la saisie arriverait à
  -- l'écran avec des trous que personne ne saurait expliquer.
  select * into v_patient from public.patients p
  where p.company_id = v_company and p.first_name = (v_scen ->> 'beneficiary');
  if not found then
    raise exception 'beneficiary % is missing from the referential', v_scen ->> 'beneficiary'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  select * into v_vehicle from public.vehicles v
  where v.company_id = v_company and v.registration = (v_scen ->> 'vehicle');
  if not found then
    raise exception 'vehicle % is missing from the referential', v_scen ->> 'vehicle'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  select d.id into v_driver from public.drivers d
  where d.company_id = v_company and d.is_active order by d.created_at limit 1;
  select p.id into v_presc from public.prescribers p
  where p.company_id = v_company order by p.created_at limit 1;
  select f.id into v_fund from public.health_funds f
  where f.company_id = v_company and f.is_active order by f.created_at limit 1;

  if v_driver is null or v_presc is null or v_fund is null then
    raise exception 'the CNDA referential is incomplete (driver, prescriber or fund)'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  v_tp := v_scen ->> 'tiers_payant';
  -- La mutuelle n'est rattachée qu'en tiers payant AMC : ailleurs, elle ferait
  -- apparaître une part complémentaire que le cas ne prévoit pas.
  if v_tp = 'TP_AMO_AMC' then
    select m.id into v_mutual from public.mutuals m
    where m.company_id = v_company and m.is_active order by m.created_at limit 1;
    if v_mutual is null then
      raise exception 'this case needs a complementary insurer in the referential'
        using errcode = 'P0002', hint = 'case_referential_incomplete';
    end if;
  end if;

  -- --- Les trajets --------------------------------------------------------
  for v_trip in select * from jsonb_array_elements(v_scen -> 'transports')
  loop
    v_rang := v_rang + 1;
    if v_rang = 1 then
      v_first := (v_trip ->> 'date')::date;
    end if;

    v_trips := v_trips || jsonb_build_array(jsonb_build_object(
      'origin_address',      v_trip ->> 'origin_address',
      'destination_address', v_trip ->> 'destination_address',
      'origin_insee',        v_trip ->> 'origin_insee',
      'destination_insee',   v_trip ->> 'destination_insee',
      'origin_finess',       coalesce(v_trip ->> 'origin_finess', ''),
      'destination_finess',  coalesce(v_trip ->> 'destination_finess', ''),
      -- L'heure est locale : le cahier écrit « 10h00 », pas un instant UTC.
      'departure_at', ((v_trip ->> 'date')::date
                       + (v_trip ->> 'departure')::time)
                      at time zone coalesce(v_comp.timezone, 'Europe/Paris'),
      'arrival_at',   ((v_trip ->> 'date')::date
                       + (v_trip ->> 'arrival')::time)
                      at time zone coalesce(v_comp.timezone, 'Europe/Paris'),
      -- Le sens alterne : le patient déposé quelque part y est repris, et
      -- c'est ce qu'éprouve le contrôle de chaînage du cas NP 01.
      'direction', case when v_rang % 2 = 1 then 'aller' else 'retour' end,
      'distance_km',               (v_trip ->> 'distance_km')::numeric,
      'passenger_count',           (v_trip ->> 'passenger_count')::smallint,
      'local_supplement_codes',    v_trip -> 'supplements',
      'toll_cents',                (v_trip ->> 'toll_cents')::integer,
      'is_tpmr',                   (v_trip ->> 'is_tpmr')::boolean,
      'empty_leg_hospitalisation', (v_trip ->> 'empty_leg_hospitalisation')::boolean,
      'is_solo_long_distance',     (v_trip ->> 'is_solo_long_distance')::boolean,
      'grande_ville_eligible',     (v_trip ->> 'grande_ville_eligible')::boolean
    ));
  end loop;

  -- --- La charge utile de saisie ------------------------------------------
  return jsonb_build_object(
    'case_code', v_case.case_code,
    'label',     v_case.label,
    'note',      v_case.note,
    'payload', jsonb_build_object(
      'beneficiary', jsonb_build_object(
        'id',                v_patient.id,
        'insurance_nature',  v_scen ->> 'insurance_nature',
        'payment_center',    coalesce(nullif(v_patient.payment_center, ''), 'CNDA TESTS')
      ),
      'prescriber', jsonb_build_object('id', v_presc),
      'driver',     jsonb_build_object('id', v_driver),
      'vehicle',    jsonb_build_object('id', v_vehicle.id),
      'prescription', jsonb_build_object(
        -- Date de prescription du mémento, commune à tous les cas.
        'issued_on',      '2025-07-01',
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'health_fund_id', v_fund,
        'mutual_id',      v_mutual,
        'maternity_date', v_scen ->> 'maternity_date'
      ),
      'transports', v_trips,
      'invoice', jsonb_build_object(
        -- FX1 par défaut : le forfait Grande Ville s'impose de lui-même dès
        -- qu'un trajet y ouvre droit, le § 9.2 rangeant les montants parmi les
        -- données non forçables.
        'forfait_kind',   'fx1',
        'issued_on',      v_first,
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'advance_waiver', case v_tp
                            when 'TP_AMO_AMC' then 'totale'
                            when 'TP_AMO_SEUL' then 'partielle'
                            else 'aucune' end,
        'direct_payment', v_tp = 'HTP',
        'shared_transport_refused', (v_scen ->> 'shared_transport_refused')::boolean
      )
    )
  );
end
$$;

comment on function public.cnda_case_draft(text) is
  'Traduit un cas de la bibliothèque en charge utile de SAISIE, à relire et compléter par l''utilisateur. N''écrit rien, ne fabrique aucune facture, et refuse en mode examen.';

revoke all on function public.cnda_case_draft(text) from public, anon;
grant execute on function public.cnda_case_draft(text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le catalogue, pour l'écran de sélection.
-- ---------------------------------------------------------------------------
create or replace function public.cnda_case_catalog()
returns table (
  case_code   text,
  label       text,
  note        text,
  trip_count  integer,
  beneficiary text,
  vehicle     text,
  tiers_payant text,
  available   boolean
)
language sql
stable
security invoker
set search_path = ''
as $$
  select l.case_code, l.label, l.note,
         jsonb_array_length(l.scenario -> 'transports'),
         l.scenario ->> 'beneficiary',
         l.scenario ->> 'vehicle',
         l.scenario ->> 'tiers_payant',
         -- Faux en mode examen : l'écran doit expliquer pourquoi, pas se
         -- contenter d'échouer au moment du clic.
         (select c.cnda_mode from public.companies c where c.id = app.current_company_id())
           = 'preexamen'
  from public.cnda_case_library l
  order by l.case_code;
$$;

comment on function public.cnda_case_catalog() is
  'Les cas de la bibliothèque, pour l''écran de sélection. `available` est faux en mode examen : le préremplissage y est refusé.';

revoke all on function public.cnda_case_catalog() from public, anon;
grant execute on function public.cnda_case_catalog() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le préremplissage, et où il s'ARRÊTE.
--
-- Cette fonction COMPOSE deux fonctions existantes : `cnda_case_draft()` pour
-- traduire le cas en saisie, `upsert_b2_invoice_draft()` pour la matérialiser.
-- Elle ne calcule rien, ne contourne rien, et ne connaît aucune règle.
--
-- CE QU'ELLE PRODUIT EST UN BROUILLON, ET RIEN DE PLUS.
--
-- Ce qui suit reste exactement ce qu'il serait après une saisie partie de zéro :
-- l'attestation du patient, sa signature ou l'impossibilité de signer, la
-- signature du transporteur, le contrôle de complétude, la validation, la mise
-- en lot, le fichier. `b2_invoice_readiness()` les réclamera tous.
--
-- Autrement dit, la bibliothèque fait gagner la RECOPIE des faits — quinze
-- champs par trajet, trente-quatre trajets — et rien du travail que le CNDA
-- vient observer.
-- ---------------------------------------------------------------------------
create or replace function public.cnda_prepare_case(
  p_case_code text,
  p_title     text default ''
)
returns public.invoices
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_draft   jsonb;
  v_payload jsonb;
begin
  -- Le refus du mode examen vient de `cnda_case_draft()` : une seule porte, un
  -- seul endroit où la règle est écrite.
  v_draft := public.cnda_case_draft(p_case_code);

  v_payload := v_draft -> 'payload';
  v_payload := jsonb_set(
    v_payload, '{invoice,title}',
    to_jsonb(coalesce(nullif(btrim(coalesce(p_title, '')), ''),
                      'Cas CNDA ' || (v_draft ->> 'case_code'))));

  return public.upsert_b2_invoice_draft(v_payload);
end
$$;

comment on function public.cnda_prepare_case(text, text) is
  'Prérempli un BROUILLON de facture depuis un cas de la bibliothèque, en composant cnda_case_draft() et upsert_b2_invoice_draft(). Attestation, signatures, contrôle de complétude, validation, lot et fichier restent à faire, comme après une saisie partie de zéro.';

revoke all on function public.cnda_prepare_case(text, text) from public, anon;
grant execute on function public.cnda_prepare_case(text, text) to authenticated, service_role;
