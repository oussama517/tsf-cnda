-- Rollback de 20260830110000_signature_asset_storage.
--
-- ATTENTION : retire les policies qui isolent les tracés de signature par
-- société. Après ce rollback, plus aucune facture n'est validable :
-- `b2_invoice_readiness` exige la signature du transporteur sans alternative.
--
-- Le bucket lui-même est CONSERVÉ. Le détruire emporterait des signatures
-- rattachées à des factures validées, dont l'empreinte est enregistrée en base
-- et qui prouvent ce qui a été transmis.

drop policy if exists signature_assets_read_own  on storage.objects;
drop policy if exists signature_assets_write_own on storage.objects;

\echo 'Bucket signature-assets conservé : il porte des tracés rattachés à des'
\echo 'factures validées. Le supprimer explicitement si nécessaire.'
