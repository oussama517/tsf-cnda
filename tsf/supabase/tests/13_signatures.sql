\echo '-- 13 : attestations de transport et signature du transporteur'

-- ---------------------------------------------------------------------------
-- Recueil d'un tracé : chemin construit par le serveur, rejeu sans doublon.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_digest  constant text := repeat('a', 64);
  v_asset   public.signature_assets;
  v_again   public.signature_assets;
  v_count   integer;
begin
  v_asset := public.register_signature_asset('attestation_patient', c_digest, 1024::bigint);

  assert v_asset.storage_path like c_company::text || '/%',
    format('Le chemin ne commence pas par la société : %s', v_asset.storage_path);
  assert v_asset.sha256 = c_digest, 'L''empreinte n''a pas été conservée.';

  -- Le même tracé recueilli deux fois ne crée pas deux actifs.
  v_again := public.register_signature_asset('attestation_patient', c_digest, 1024::bigint);
  assert v_again.id = v_asset.id, 'Un tracé identique a créé un second actif.';

  select count(*) into v_count
  from public.signature_assets where sha256 = c_digest;
  assert v_count = 1, format('%s actifs pour une même empreinte.', v_count);

  assert test.raises(
    $q$select public.register_signature_asset('attestation_patient', 'pas-une-empreinte', 10::bigint)$q$,
    'invalid_digest'
  ), 'Une empreinte malformée a été acceptée.';

  -- Une signature est un fait : elle ne se corrige pas, même pour son auteur.
  assert test.raises(format(
    $q$update public.signature_assets set sha256 = '%s' where id = '%s'$q$,
    repeat('b', 64), v_asset.id
  )), 'Un tracé de signature a pu être réécrit depuis l''application.';
end
$$;

reset role;

-- La même garantie doit tenir sans le filet des privilèges.
do $$
begin
  assert test.raises(
    $q$update public.signature_assets set byte_size = 1 where sha256 = repeat('a', 64)$q$,
    'signature_immutable'
  ), 'Un tracé a pu être réécrit par un rôle privilégié.';
  assert test.raises(
    $q$delete from public.signature_assets where sha256 = repeat('a', 64)$q$,
    'signature_immutable'
  ), 'Un tracé a pu être supprimé par un rôle privilégié.';
end
$$;

rollback;

-- ---------------------------------------------------------------------------
-- Écart n° 1 : l'attestation est recueillie à la fin de CHAQUE transport.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_leg1  constant uuid := '50000000-0000-0000-0000-000000000002';
  v_att   public.transport_attestations;
begin
  assert (select count(*) from public.b2_invoice_readiness(c_ready) where severity = 'error') = 0,
    'La facture de démonstration devrait être complète.';

  -- Sans attestation, la facturation est bloquée et la fiche fautive désignée.
  delete from public.transport_attestations where transport_job_id = c_leg1;

  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'transport.attestation_missing'
      and source_module = 'transport' and source_id = c_leg1
      and severity = 'error'
  ), 'Un transport sans attestation n''empêche pas la facturation.';

  -- Recueillie, mais ni signée ni marquée impossible : toujours bloquant.
  v_att := public.attest_transport(c_leg1, 'Paris', current_date, null, false, false);
  assert v_att.transport_job_id = c_leg1, 'L''attestation n''a pas été rattachée au transport.';

  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'transport.attestation_unsigned' and source_id = c_leg1
  ), 'Une attestation ni signée ni impossible a été acceptée.';

  -- Marquée impossible : le manque disparaît.
  v_att := public.attest_transport(c_leg1, 'Paris', current_date, null, true, false);
  assert not exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code in ('transport.attestation_unsigned', 'transport.attestation_missing')
  ), 'L''impossibilité de signer ne lève pas le blocage.';

  -- Signer ET déclarer l'impossibilité est contradictoire à l'impression.
  assert test.raises(format($q$
    select public.attest_transport('%s', 'Paris', current_date,
      (select id from public.signature_assets limit 1), true, false)
  $q$, c_leg1), 'signature_exclusive'),
    'Une attestation a pu être à la fois signée et impossible à signer.';

  -- Rejeu : une seule attestation par transport, jamais deux.
  perform public.attest_transport(c_leg1, 'Lyon', current_date, null, true, false);
  assert (select count(*) from public.transport_attestations where transport_job_id = c_leg1) = 1,
    'Le rejeu a créé une seconde attestation.';
  assert (select place from public.transport_attestations where transport_job_id = c_leg1) = 'Lyon',
    'Le rejeu n''a pas mis à jour l''attestation.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Écart n° 2 : la signature du transporteur est manuelle et propre à la
-- facture. Le cachet permanent de la société ne la remplace pas.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_ready   constant uuid := '70000000-0000-0000-0000-000000000090';
  v_asset   public.signature_assets;
  v_invoice public.invoices;
begin
  -- Une société dotée d'une signature permanente ne dispense pas de signer.
  update public.companies
     set signature_storage_path = c_company::text || '/signatures/permanente.png'
   where id = c_company;

  update public.invoices
     set company_signature_asset_id = null, company_signed_at = null
   where id = c_ready;

  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'invoice.carrier_signature_missing' and severity = 'error'
  ), 'Le cachet permanent de la société a tenu lieu de signature de facture.';

  assert test.raises(format($q$select public.validate_invoice('%s')$q$, c_ready), 'invoice_incomplete'),
    'Une facture non signée par le transporteur a été validée.';

  -- Un tracé d'un autre genre n'est pas une signature de transporteur.
  v_asset := public.register_signature_asset('attestation_patient', repeat('c', 64), 512::bigint);
  assert test.raises(format(
    $q$select public.sign_invoice_as_carrier('%s', '%s')$q$, c_ready, v_asset.id
  ), 'wrong_signature_kind'),
    'Une signature de patient a pu servir de signature de transporteur.';

  -- Chemin nominal.
  v_asset := public.register_signature_asset('signature_transporteur', repeat('d', 64), 512::bigint);
  v_invoice := public.sign_invoice_as_carrier(c_ready, v_asset.id, 'Paris');
  assert v_invoice.company_signature_asset_id = v_asset.id,
    'La signature du transporteur n''a pas été enregistrée.';
  assert v_invoice.company_signed_at is not null,
    'La signature du transporteur n''est pas horodatée.';
  assert v_invoice.signed_city = 'Paris', 'Le lieu de signature n''a pas été retenu.';

  assert (select count(*) from public.b2_invoice_readiness(c_ready) where severity = 'error') = 0,
    'La facture reste incomplète après signature du transporteur.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Écart n° 3 : deux « Fait à / Le » distincts, entreprise et assuré.
-- Écart n° 4 : le refus du transport partagé se déclare par trajet.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_leg1  constant uuid := '50000000-0000-0000-0000-000000000002';
begin
  update public.invoices set attestation_city = '', attestation_on = null where id = c_ready;
  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'invoice.attestation_place_missing'
  ), 'Le « Fait à » de l''assuré peut rester vide alors que celui de l''entreprise est rempli.';

  update public.invoices set attestation_city = 'Paris', attestation_on = current_date where id = c_ready;

  -- Une série qui mêle trajets refusés et acceptés doit être scindée : le
  -- cahier des charges consolidé l'impose, et une facture hétérogène serait
  -- rejetée.
  update public.transport_attestations set shared_transport_refused = true
   where transport_job_id = c_leg1;

  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'invoice.mixed_shared_refusal' and severity = 'error'
  ), 'Une facture mêlant trajets refusés et acceptés a été acceptée.';

  -- Tous refusés, mais la facture ne le dit pas : incohérence signalée.
  update public.transport_attestations set shared_transport_refused = true
   where transport_job_id = any (app.invoice_transport_ids(c_ready));

  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'invoice.shared_refusal_mismatch'
  ), 'Le refus déclaré par les trajets n''est pas confronté à celui de la facture.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Figement et instantané.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_leg1  constant uuid := '50000000-0000-0000-0000-000000000002';
  v_payload jsonb;
begin
  perform public.validate_invoice(c_ready);

  -- Une attestation portée par une facture validée a été imprimée : elle ne
  -- bouge plus.
  assert test.raises(format($q$
    update public.transport_attestations set place = 'Lyon' where transport_job_id = '%s'
  $q$, c_leg1), 'attestation_frozen'),
    'L''attestation d''une facture validée a pu être modifiée.';

  assert test.raises(format($q$
    delete from public.transport_attestations where transport_job_id = '%s'
  $q$, c_leg1), 'attestation_frozen'),
    'L''attestation d''une facture validée a pu être supprimée.';

  select payload into v_payload
  from public.b2_invoice_snapshots where invoice_id = c_ready;

  assert v_payload #>> '{template_sha256}'
       = '81ca9ad768cab7e89397511a60127aada684404caebfa44933b32cb40153f916',
    'L''empreinte du modèle AcroForm n''est pas figée dans l''instantané.';
  assert v_payload #>> '{company_signature,signature_sha256}' is not null,
    'L''empreinte de la signature du transporteur n''est pas figée.';
  assert v_payload #>> '{transports,0,attestation,attested_on}' is not null,
    'L''attestation de fin de transport n''est pas figée dans l''instantané.';
  assert v_payload #>> '{insured_attestation,place}' is not null,
    'Le « Fait à » de l''assuré n''est pas figé dans l''instantané.';

  -- Aucune URL ni aucun chemin de signature ne doit circuler dans l'instantané.
  assert v_payload::text not like '%/signatures/%',
    'Un chemin de stockage de signature figure dans l''instantané.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Isolation multi-société.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;
do $$
begin
  assert (select count(*) from public.signature_assets) = 0,
    'Une société voit les signatures d''une autre société.';
  assert (select count(*) from public.transport_attestations) = 0,
    'Une société voit les attestations d''une autre société.';
end
$$;
reset role;
rollback;
\echo '   ok'
