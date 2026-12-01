-- Rollback de 20260917210000_attestation_assure_facture.
--
-- La fonction n'ajoute aucune colonne : la retirer suffit, et les attestations
-- déjà enregistrées restent en place — ce sont des données de facturation.
drop function if exists public.sign_invoice_as_insured(uuid, uuid, boolean, text, date);
