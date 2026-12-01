-- Rollback de 20260830100000_b2_invoice_draft.
--
-- Retire la seule voie par laquelle l'application matérialise une facture 606b
-- depuis la saisie. Après ce rollback, le parcours redevient purement local et
-- l'aperçu réaffiche le fond officiel vierge.
--
-- Aucune donnée n'est détruite : la fonction n'a créé que des lignes métier
-- ordinaires, soumises à la RLS, qui restent lisibles et modifiables par les
-- rubriques existantes.

drop function if exists public.upsert_b2_invoice_draft(jsonb);
