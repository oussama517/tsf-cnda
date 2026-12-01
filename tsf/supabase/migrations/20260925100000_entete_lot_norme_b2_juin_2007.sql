-- =============================================================================
-- 20260925100000_entete_lot_norme_b2_juin_2007
-- En-tête de fichier (type 000) et de lot (type 1) : valeurs de norme confirmées
-- sur le cahier des charges de la norme B2 juin 2007.
-- Rollback : supabase/rollback/20260925100000_entete_lot_norme_b2_juin_2007.sql
--
-- POURQUOI CE LOT
--
-- Cinq zones d'en-tête portaient une valeur « à confirmer », devinée faute
-- d'avoir la norme B2 juin 2007 : l'application l'affichait elle-même
-- (« positions du plan B2 restent à confirmer contre la norme de juin 2007 »).
-- En septembre 2026, le support du CNDA a analysé un flux de diagnostic et a
-- confirmé que ces zones font ÉCARTER le flux de la chaîne de traitement du
-- central — ce qui explique l'absence de RSP sur les 24 cas :
--
--   « - Type 000 [pos 62-65] La norme est erronée
--     - Type 1 [pos 70-71] La version de la norme utilisée est erronée (B2)
--     - Type 1 [pos 79-80] Le code norme est erroné
--     - Type 1 [pos 81] Le top certification du lot est valorisé à tort
--     - Type 1 [pos 88] L'unité monétaire de facturation est erroné »
--
-- Les valeurs exactes viennent du « Cahier des charges de la norme B2 —
-- version juin 2007 avec errata » (Assurance Maladie, ameli.fr), types 000 et 1,
-- et de son ANNEXE 4 CODES NORMES : « TA = transports sanitaires et taxis ».
--
--   Type 000, 62-65 « Norme »              : code annexe 4, cadré à gauche → TA
--   Type 000, 66-67 « Version de norme »   : B2                    (déjà correct)
--   Type 1,   70-71 « Version de norme utilisée » : B2
--   Type 1,   79-80 « Code norme »          : code annexe 4        → TA
--   Type 1,   81    « Top certification du lot » : blanc = B2 non sécurisée,
--                                            non chiffrée (notre cas IRIS/B2)
--   Type 1,   82-87 « Numéro de version de norme » : 062007
--   Type 1,   88    « Unité monétaire »     : U = monnaie unique (euros)
--
-- Le numéro de version de norme (82-87) n'avait aucune constante : la zone,
-- numérique, partait donc à « 000000 » au lieu de « 062007 ». Le CNDA ne l'a
-- pas encore signalée (le flux est écarté avant), mais la norme la fixe : on la
-- corrige dans le même lot.
--
-- PORTÉE. Modification de DONNÉES uniquement (public.b2_field_constants), aucune
-- structure touchée, aucun reset. Ne touche ni au numéro de certification GIE,
-- ni au chiffrement, ni au profil GIE validé : ces zones sont l'en-tête B2, que
-- rien n'avait encore validé et que le CNDA vient de corriger.
-- =============================================================================

-- Type 000 — zone « Norme » (62-65) : code de l'annexe 4, cadré à gauche.
update public.b2_field_constants
   set value = 'TA',
       source = 'Norme B2 juin 2007, type 000 pos 62-65 ; annexe 4 : TA transports sanitaires et taxis',
       confirmed = true
 where record_type = '000' and field_key = 'norme';

-- Type 000 — « Version de norme » (66-67) : déjà « B2 », on source sur la norme.
update public.b2_field_constants
   set source = 'Norme B2 juin 2007, type 000 pos 66-67 : valeur B2',
       confirmed = true
 where record_type = '000' and field_key = 'version_norme';

-- Type 1 — « Version de norme utilisée » (70-71) : B2.
update public.b2_field_constants
   set value = 'B2',
       source = 'Norme B2 juin 2007, type 1 pos 70-71 : version de norme utilisée = B2',
       confirmed = true
 where record_type = '1' and field_key = 'version_norme_utilisee';

-- Type 1 — « Code norme » (79-80) : code de l'annexe 4.
update public.b2_field_constants
   set value = 'TA',
       source = 'Norme B2 juin 2007, type 1 pos 79-80 ; annexe 4 : TA',
       confirmed = true
 where record_type = '1' and field_key = 'code_norme';

-- Type 1 — « Top certification du lot » (81) : blanc pour un B2 non sécurisé,
-- non chiffré (S/F/D réservés à SESAM). Une constante vide écrit un blanc.
update public.b2_field_constants
   set value = '',
       source = 'Norme B2 juin 2007, type 1 pos 81 : blanc = B2 non sécurisée, non chiffrée',
       confirmed = true
 where record_type = '1' and field_key = 'top_certification';

-- Type 1 — « Unité monétaire de facturation » (88) : U = monnaie unique (euros).
update public.b2_field_constants
   set value = 'U',
       source = 'Norme B2 juin 2007, type 1 pos 88 : U = monnaie unique, montants en euros',
       confirmed = true
 where record_type = '1' and field_key = 'unite_monetaire';

-- Type 1 — « Numéro de version de norme » (82-87) : 062007. La zone n'avait pas
-- de constante et partait à zéro ; on l'ajoute.
insert into public.b2_field_constants (record_type, field_key, value, source, confirmed)
values ('1', 'numero_version_norme', '062007',
        'Norme B2 juin 2007, type 1 pos 82-87 : valeur 062007', true)
on conflict (record_type, field_key)
  do update set value = excluded.value, source = excluded.source, confirmed = excluded.confirmed;
