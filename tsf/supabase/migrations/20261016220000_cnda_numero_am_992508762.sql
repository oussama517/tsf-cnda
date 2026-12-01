-- =============================================================================
-- Société de recette CNDA (TAXIS CNDA) : bascule du numéro vers 992508762.
--
-- Le CNDA a attribué le numéro 992508762 en remplacement de 992521013, ce
-- dernier ayant été rejeté « PARTENAIRE DE SANTE INCONNU » (motif 0512) par le
-- Système Central de test. Le nouveau numéro doit figurer :
--
--   * au type 000, positions 6-19 (émetteur) — alimenté par b2_emitter_number ;
--   * au numéro PS des types 1 (pos 2-10), 2, 2E, 4, 4A, 4T, 4U, 5 et 6 —
--     alimenté par am_number (v_ps dans public.b2_flow).
--
-- Les deux champs portaient 992521013 ; on les met tous deux à 992508762.
--
-- GARDES. La mise à jour ne vise que TAXIS CNDA (agrément TESTCNDA0100) et ne
-- s'applique que si l'ancien numéro est encore en place : rejouable sans effet,
-- et sans risque pour la société HK INVEST (profil GIE VALID-PTV, gelé) ni pour
-- les flux déjà transmis, dont les fichiers sont figés en base.
-- =============================================================================

update public.companies
   set am_number         = '992508762',
       b2_emitter_number = '992508762'
 where name                = 'TAXIS CNDA'
   and b2_agreement_number = 'TESTCNDA0100'
   and am_number           = '992521013'
   and b2_emitter_number   = '992521013';

-- Rollback (manuel) :
-- update public.companies
--    set am_number = '992521013', b2_emitter_number = '992521013'
--  where name = 'TAXIS CNDA' and b2_agreement_number = 'TESTCNDA0100'
--    and am_number = '992508762' and b2_emitter_number = '992508762';
