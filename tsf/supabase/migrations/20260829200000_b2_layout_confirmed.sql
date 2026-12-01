-- =============================================================================
-- 20260829200000_b2_layout_confirmed
-- Le plan des enregistrements B2 cesse d'être déduit.
-- Rollback : supabase/rollback/20260829200000_b2_layout_confirmed.sql
--
-- SOURCES ENFIN DISPONIBLES
--
--   * « NORMES B2 INTER-REGIMES — Cahier des Charges, juin 2007 avec errata »,
--     CNAMTS/CCMSA/RSI/UNRS : types 000, 1, 2, 2E, 4, 5, 6, 999.
--   * « Annexe 29 à la norme B2 TA (Taxis) », 21/07/2021 : types 4A, 4T, 4U et
--     structuration propre au taxi.
--   * « Annexe à la norme B2 TA », 01/02/2012 rév. 24/04/2012 : majoration pour
--     courte distance et indicateur de période de réalisation du trajet.
--   * « Annexe 10 — codification des prestations », mise à jour mars 2026 :
--     confirme les codes FX1, FX2, KXN, SX1, PEA, TMR, AB0, AB2, AB3, AB4,
--     NXN, NXF et RX1 comme prestations de la norme TA.
--
-- Ces documents sont protégés par le droit d'auteur de leurs co-auteurs ; ils
-- ne sont donc PAS versionnés dans le dépôt. Seules les positions qu'ils
-- définissent le sont, ce que le présent plan matérialise.
--
-- CE QUE LA LECTURE A CORRIGÉ
--
-- Neuf des seize positions déduites étaient FAUSSES, et deux erreurs de
-- structure les dépassaient :
--
--   1. Le type d'enregistrement ne tient sur trois caractères que pour 000 et
--      999. Tous les autres tiennent sur UN caractère en position 1, et c'est
--      le « complément de type » en position 36 qui distingue 2A de 2E, ou 4A
--      de 4T, 4U et 4. Le générateur écrivait « 2A » sur deux positions,
--      écrasant le début du numéro de partenaire de santé.
--   2. Le code acte est en 74-78, pas en 64-67 : il tombait dans la zone tarif
--      de l'exécutant.
--
-- Détail des positions rectifiées, toutes dans le type 2 :
--   NIR 12-24 (et non 4-16) · clé 25-26 (et non 17-18) · rang de naissance 102
--   (et non 19) · grand régime 49-50 (et non 20-21) · caisse 51-53 (et non
--   22-24) · centre 54-57 (et non 52-55) · date de naissance 96-101 (et non
--   46-51) · nature d'assurance 77-78 (et non 56-57) · exonération 79 (et non
--   58).
--
-- Le numéro de lot n'appartient pas au type 000 mais au type 1, en 20-22 ; et
-- la date de création du fichier est en 56-61, non en 20-25 qui est un filler.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Le gabarit d'un enregistrement.
--
-- La norme impose 128 caractères, le type sur un ou trois caractères selon le
-- cas, et le complément de type en position 36. Écrire « 4U » en positions 1-2
-- décalerait toute la suite.
-- ---------------------------------------------------------------------------
create or replace function app.b2_blank(p_type text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_type
    -- Bornes de fichier : trois caractères, positions 1 à 3.
    when '000' then rpad('000', 128, ' ')
    when '999' then rpad('999', 128, ' ')
    -- Tous les autres : un caractère en position 1…
    when '1'   then rpad('1', 128, ' ')
    when '2'   then rpad('2', 128, ' ')
    when '5'   then rpad('5', 128, ' ')
    when '6'   then rpad('6', 128, ' ')
    when '4'   then rpad('4', 128, ' ')
    -- …et le complément de type en position 36.
    when '2A'  then overlay(rpad('2', 128, ' ') placing 'A' from 36 for 1)
    when '2E'  then overlay(rpad('2', 128, ' ') placing 'E' from 36 for 1)
    when '4A'  then overlay(rpad('4', 128, ' ') placing 'A' from 36 for 1)
    when '4T'  then overlay(rpad('4', 128, ' ') placing 'T' from 36 for 1)
    when '4U'  then overlay(rpad('4', 128, ' ') placing 'U' from 36 for 1)
    else rpad(p_type, 128, ' ')
  end
$$;

comment on function app.b2_blank(text) is
  'Enregistrement vierge de 128 caractères : type en position 1 (ou 1-3 pour 000 et 999), complément de type en position 36.';

-- ---------------------------------------------------------------------------
-- Clé de contrôle des numéros d'identification — annexe 5, « CLE TYPE 1-2 ».
--
-- Elle protège le numéro de partenaire de santé, celui du prescripteur et celui
-- de l'exécutant. Un numéro dont la clé est fausse fait rejeter la facture,
-- et rien ne le signalait jusqu'ici.
-- ---------------------------------------------------------------------------
create or replace function app.b2_identifier_key(p_number text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(coalesce(p_number, ''), '[^0-9]', '', 'g');
  v_sum    integer := 0;
  v_rank   integer;
  v_value  integer;
  i        integer;
begin
  if length(v_digits) = 0 then
    return null;
  end if;

  -- « Numéroter les chiffres de la droite vers la gauche, multiplier par 1 les
  -- rangs pairs, par 2 les rangs impairs, additionner CHIFFRE PAR CHIFFRE. »
  -- C'est bien la somme des chiffres du produit, et non le produit lui-même :
  -- 8 × 2 = 16 compte pour 1 + 6.
  for i in 1..length(v_digits) loop
    v_rank  := length(v_digits) - i + 1;
    v_value := substring(v_digits from i for 1)::integer;
    if v_rank % 2 = 1 then
      v_value := v_value * 2;
      if v_value > 9 then
        v_value := (v_value / 10) + (v_value % 10);
      end if;
    end if;
    v_sum := v_sum + v_value;
  end loop;

  return (10 - (v_sum % 10)) % 10;
end
$$;

comment on function app.b2_identifier_key(text) is
  'Clé de contrôle des numéros d''identification B2, annexe 5 du cahier des charges juin 2007.';

revoke all on function app.b2_identifier_key(text) from public, anon;
grant execute on function app.b2_identifier_key(text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le plan, entièrement reconstruit sur les sources.
--
-- Toutes les lignes deviennent confirmées : aucune position ne reste déduite.
-- ---------------------------------------------------------------------------
delete from public.b2_field_layout;

-- --- Champs communs à tous les enregistrements de facture -------------------
-- Positions 2-35 identiques du type 2 au type 5. Les répéter par type est
-- volontaire : le générateur écrit par (type, champ), et une table qui les
-- factoriserait rendrait chaque écriture ambiguë.
do $$
declare
  v_type text;
begin
  foreach v_type in array array['2', '2A', '2E', '4', '4A', '4T', '4U', '5']
  loop
    insert into public.b2_field_layout (record_type, field_key, start_pos, length, kind, source, confirmed)
    values
      (v_type, 'numero_ps',       2,  9, 'N', 'Norme B2 juin 2007, type 2', true),
      (v_type, 'nir_assure',     12, 13, 'A', 'Norme B2 juin 2007, type 2', true),
      (v_type, 'cle_nir',        25,  2, 'N', 'Norme B2 juin 2007, type 2', true),
      (v_type, 'numero_facture', 27,  9, 'N', 'Norme B2 juin 2007, type 2', true)
    on conflict (record_type, field_key) do nothing;
  end loop;
end
$$;

insert into public.b2_field_layout (record_type, field_key, start_pos, length, kind, source, confirmed)
values
  -- --- TYPE 000 : début de fichier -----------------------------------------
  ('000', 'type_emetteur',          4,  2, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'numero_emetteur',        6, 14, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'type_destinataire',     26,  2, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'numero_destinataire',   28, 14, 'N', 'Norme B2 juin 2007, type 000', true),
  ('000', 'application',           48,  2, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'identification_fichier',50,  6, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'date_creation',         56,  6, 'N', 'Norme B2 juin 2007, type 000', true),
  ('000', 'norme',                 62,  4, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'version_norme',         66,  2, 'A', 'Norme B2 juin 2007, type 000', true),
  ('000', 'longueur_enregistrement',83, 3, 'N', 'Norme B2 juin 2007, type 000', true),
  ('000', 'zone_message',          92, 37, 'A', 'Norme B2 juin 2007, type 000', true),

  -- --- TYPE 1 : début de lot -----------------------------------------------
  ('1', 'numero_ps',                2,  9, 'N', 'Norme B2 juin 2007, type 1', true),
  ('1', 'origine_fichier',         11,  6, 'A', 'Norme B2 juin 2007, type 1', true),
  ('1', 'organisme_destinataire',  17,  3, 'N', 'Norme B2 juin 2007, type 1', true),
  ('1', 'numero_lot',              20,  3, 'N', 'Norme B2 juin 2007, type 1', true),
  ('1', 'raison_sociale',          30, 40, 'A', 'Norme B2 juin 2007, type 1', true),
  ('1', 'version_norme_utilisee',  70,  2, 'A', 'Norme B2 juin 2007, type 1', true),
  ('1', 'date_creation_lot',       72,  6, 'N', 'Norme B2 juin 2007, type 1', true),
  ('1', 'code_norme',              79,  2, 'A', 'Norme B2 juin 2007, type 1', true),
  ('1', 'top_certification',       81,  1, 'A', 'Norme B2 juin 2007, type 1', true),
  ('1', 'numero_version_norme',    82,  6, 'N', 'Norme B2 juin 2007, type 1', true),
  ('1', 'unite_monetaire',         88,  1, 'A', 'Norme B2 juin 2007, type 1', true),

  -- --- TYPE 2 / 2A : début de facture --------------------------------------
  ('2', 'marquage_facture',        37,  1, 'A', 'Norme B2 juin 2007, type 2', true),
  ('2', 'nature_operation',        39,  1, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'date_facturation',        40,  6, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'code_grand_regime',       49,  2, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'caisse_gestionnaire',     51,  3, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'centre_gestionnaire',     54,  4, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'nature_piece_justificative', 58, 1, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'numero_prescripteur',     59,  9, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'date_prescription',       68,  6, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'nature_assurance',        77,  2, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'justification_exoneration', 79, 1, 'A', 'Norme B2 juin 2007, type 2', true),
  ('2', 'date_accident',           86,  9, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'date_naissance',          96,  6, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'rang_naissance',         102,  1, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'specialite_prescripteur',113,  2, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'destinataire_reglement', 115,  2, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'type_contrat_oc',        117,  2, 'N', 'Norme B2 juin 2007, type 2', true),
  ('2', 'numero_oc',              119, 10, 'A', 'Norme B2 juin 2007, type 2', true),

  -- --- TYPE 2E : identifiants RPPS et structure ----------------------------
  ('2E', 'rpps_prescripteur',      37, 11, 'N', 'Norme B2 juin 2007, type 2E', true),
  ('2E', 'structure_prescripteur', 48, 14, 'A', 'Norme B2 juin 2007, type 2E', true),

  -- --- TYPE 4T : complément ligne transport, propre au taxi ----------------
  -- L'annexe 29 impose de FORCER À ZÉRO les données obligatoires pour les
  -- transports sanitaires mais sans objet pour les taxis : le forfait taxi est
  -- porté par un acte FX1/FX2 en type 4A, pas par la mécanique de forfait du
  -- type 4T.
  ('4T', 'sequence',               37,  2, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'serie',                  46,  1, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'transport_hospitalisation', 47, 1, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'longue_distance',        48,  1, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'type_forfait',           50,  1, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'pu_forfait',             51,  6, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'quantite_forfaits',      57,  2, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'quantite_forfaits_nuit', 59,  2, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'quantite_forfaits_ferie',61,  2, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'pu_kilometre',           63,  6, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'km_sans_majoration_inf', 69,  4, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'km_sans_majoration_sup', 73,  4, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'km_nuit_inf',            77,  4, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'km_nuit_sup',            81,  4, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'km_ferie_inf',           85,  4, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'km_ferie_sup',           89,  4, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'type_supplement',        93,  1, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'quantite_supplement',    94,  2, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'montant_supplement',     96,  6, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'quantite_peage',        102,  2, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'montant_peage',         104,  6, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'montant_abattements',   110,  7, 'N', 'Annexe 29 norme B2 TA, type 4T', true),
  ('4T', 'montant_courte_distance',117, 7, 'N', 'Annexe norme B2 TA 24/04/2012, type 4T', true),

  -- --- TYPE 4U : détail d'un trajet ----------------------------------------
  ('4U', 'sequence',               37,  2, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'date_depart',            39,  6, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'heure_depart',           45,  4, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'departement_depart',     49,  2, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'commune_depart',         51,  3, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'immatriculation',        54,  9, 'A', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'nom_conducteur',         63,  8, 'A', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'prenom_conducteur',      71,  3, 'A', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'nom_accompagnateur',     74,  8, 'A', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'prenom_accompagnateur',  82,  3, 'A', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'date_arrivee',           85,  6, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'heure_arrivee',          91,  4, 'N', 'Norme B2 juin 2007, type 4U', true),
  ('4U', 'lieu_arrivee',           95,  5, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'nombre_malades',        100,  1, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'pourcentage_abattement',101,  2, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'montant_abattement',    103,  6, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'km_factures',           109,  4, 'N', 'Annexe norme B2 TA 24/04/2012, type 4U', true),
  ('4U', 'distance_reelle',       113,  4, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'utilisation_distancier',117,  1, 'A', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'niveau_certification',  118,  1, 'N', 'Annexe 29 norme B2 TA, type 4U', true),
  ('4U', 'montant_courte_distance',119, 6, 'N', 'Annexe norme B2 TA 24/04/2012, type 4U', true),
  ('4U', 'indicateur_periode',    125,  1, 'A', 'Annexe norme B2 TA 24/04/2012, type 4U', true),

  -- --- TYPE 5 : fin de facture ---------------------------------------------
  ('5', 'nombre_type_4',           39,  3, 'N', 'Norme B2 juin 2007, type 5', true),
  ('5', 'total_facture',           58,  8, 'N', 'Norme B2 juin 2007, type 5', true),
  ('5', 'total_amo',               66,  8, 'N', 'Norme B2 juin 2007, type 5', true),
  ('5', 'participation_assure',    74,  8, 'N', 'Norme B2 juin 2007, type 5', true),
  ('5', 'total_amc',               82,  8, 'N', 'Norme B2 juin 2007, type 5', true),

  -- --- TYPE 6 : fin de lot -------------------------------------------------
  ('6', 'numero_ps',                2,  9, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'nombre_factures',         11,  3, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'nombre_lignes_actes',     14,  4, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'comptabilisation_type_2', 18,  4, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'total_type_5',            22,  3, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'montant_facture',         25,  9, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'montant_amo',             34,  9, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'montant_amc',             43,  9, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'numero_lot',              52,  3, 'N', 'Norme B2 juin 2007, type 6', true),
  ('6', 'numero_agrement',         61, 12, 'A', 'Norme B2 juin 2007, type 6', true),

  -- --- TYPE 999 : fin de fichier -------------------------------------------
  ('999', 'type_emetteur',          4,  2, 'A', 'Norme B2 juin 2007, type 999', true),
  ('999', 'numero_emetteur',        6, 14, 'N', 'Norme B2 juin 2007, type 999', true),
  ('999', 'type_destinataire',     26,  2, 'A', 'Norme B2 juin 2007, type 999', true),
  ('999', 'numero_destinataire',   28, 14, 'N', 'Norme B2 juin 2007, type 999', true),
  ('999', 'application',           48,  2, 'A', 'Norme B2 juin 2007, type 999', true),
  ('999', 'identification_fichier',50,  6, 'A', 'Norme B2 juin 2007, type 999', true),
  ('999', 'volume_fichier',        56,  8, 'N', 'Norme B2 juin 2007, type 999', true),
  ('999', 'nombre_lots',           83,  3, 'N', 'Norme B2 juin 2007, type 999', true);

-- --- Champs monétaires et d'acte, communs aux types 4, 4A et 4T -------------
-- L'annexe 29 précise que les types 4A et 4T reprennent le plan du type 4 ;
-- seuls le complément de type et quelques champs changent.
do $$
declare
  v_type text;
begin
  foreach v_type in array array['4', '4A']
  loop
    insert into public.b2_field_layout (record_type, field_key, start_pos, length, kind, source, confirmed)
    values
      (v_type, 'mode_traitement',      39,  2, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'discipline',           41,  3, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'code_accord_prealable',50,  1, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'numero_executant',     55,  9, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'date_acte',            68,  6, 'N', 'Norme B2 juin 2007, type 4', true),
      -- Le code acte est ici, et non en 64 : cinq caractères cadrés à gauche,
      -- la position 78 recevant un éventuel complément d'acte.
      (v_type, 'code_acte',            74,  5, 'A', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'quantite',             79,  2, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'coefficient',          81,  6, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'denombrement',         87,  2, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'prix_unitaire',        89,  7, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'base_remboursement',   96,  7, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'taux_remboursement',  103,  3, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'montant_amo',         106,  7, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'depense',             113,  7, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'qualificatif_depense',120,  1, 'A', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'code_lieu',           121,  1, 'N', 'Norme B2 juin 2007, type 4', true),
      (v_type, 'montant_amc',         122,  7, 'N', 'Norme B2 juin 2007, type 4', true)
    on conflict (record_type, field_key) do nothing;
  end loop;
end
$$;

-- ---------------------------------------------------------------------------
-- Le plan ne comporte plus de position déduite. La fonction reste : elle
-- redeviendrait utile si une évolution de la norme précédait sa publication.
-- ---------------------------------------------------------------------------
comment on function public.b2_layout_gaps() is
  'Positions non confirmées. Doit renvoyer zéro ligne depuis la lecture de la norme B2 juin 2007 et de l''annexe 29.';
