-- Rollback de 20260918120000_cas_non_passants_bibliotheque.
--
-- Retire de la bibliothèque les trois cas non passants et rétablit le
-- commentaire de la table. Les brouillons déjà préremplis depuis ces cas
-- restent en place : ce sont des factures de la société, pas des lignes de la
-- bibliothèque.

delete from public.cnda_case_library where case_code in ('NP 01', 'NP 02', 'NP 03');

comment on table public.cnda_case_library is
  'Les faits des cas passants du cahier de test CNDA. Aucune facture n''en sort directement : cnda_case_draft() rend une saisie à relire, jamais un document.';
