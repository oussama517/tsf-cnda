-- =============================================================================
-- 20260830110000_signature_asset_storage
-- Le bucket privé qui reçoit les tracés de signature.
-- Rollback : supabase/rollback/20260830110000_signature_asset_storage.sql
--
-- POURQUOI
--
-- `register_signature_asset()` fabrique depuis la phase signatures un chemin
-- de la forme :
--
--   <company_id>/signatures/<kind>/<sha256>.png
--
-- mais aucun bucket ne l'accueillait. La conséquence n'était pas cosmétique :
-- `b2_invoice_readiness` exige `invoice.carrier_signature_missing` SANS
-- alternative — contrairement à l'attestation du patient, qui admet
-- l'impossibilité de signer. Sans actif de signature déposable, aucune facture
-- n'était validable, et donc aucun lot B2 transmissible.
--
-- POURQUOI PRIVÉ
--
-- Un tracé de signature est une donnée biométrique comportementale. Une URL
-- publique, même longue, est indexable et définitive. Le bucket est donc privé
-- et ne se lit que par URL signée à durée limitée.
--
-- LA FRONTIÈRE EST LE CHEMIN
--
-- Le préfixe `<company_id>` n'isole rien par lui-même : sans policy, tout
-- compte authentifié lirait le dossier d'une autre société en devinant son
-- identifiant. Les policies ci-dessous font du premier segment la frontière,
-- comme pour `invoice-documents`.
-- =============================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('signature-assets', 'signature-assets', false, 1048576, array['image/png'])
on conflict (id) do update
  set public             = false,
      file_size_limit    = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists signature_assets_read_own on storage.objects;
create policy signature_assets_read_own on storage.objects
  for select to authenticated
  using (
    bucket_id = 'signature-assets'
    and app.storage_company_id(name) = app.current_company_id()
  );

drop policy if exists signature_assets_write_own on storage.objects;
create policy signature_assets_write_own on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'signature-assets'
    and app.storage_company_id(name) = app.current_company_id()
  );

-- NI mise à jour, NI suppression, délibérément.
--
-- La table `signature_assets` est déjà immuable — le trigger
-- `app.forbid_signature_mutation()` refuse tout UPDATE et tout DELETE. Laisser
-- le fichier modifiable alors que sa ligne ne l'est pas ferait diverger
-- l'empreinte enregistrée du tracé réellement stocké, et l'empreinte est
-- précisément ce qui rattache une signature à la facture qu'elle signe.
--
-- Le nom du fichier étant le SHA-256 du contenu, réécrire n'aurait de toute
-- façon aucun sens : un tracé différent produit un autre chemin.
