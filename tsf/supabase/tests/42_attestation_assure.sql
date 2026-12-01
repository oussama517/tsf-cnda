\echo '-- 42 : attestation de l''assuré portée par la facture'

-- ---------------------------------------------------------------------------
-- `b2_invoice_readiness` réclame l'attestation de l'assuré — lieu, date, puis
-- signature ou impossibilité de signer — mais rien ne permettait de
-- l'enregistrer : une facture saisie dans l'application restait bloquée.
--
-- Ce fichier éprouve les deux bords de `sign_invoice_as_insured` : la
-- validation refusée tant que l'attestation manque, et la validation acquise
-- dès qu'elle est correctement recueillie. Entre les deux, les refus propres à
-- la fonction : signer tout en se déclarant dans l'impossibilité de signer,
-- ne fournir ni l'un ni l'autre, ou omettre le lieu.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_inv   public.invoices;
  v_asset public.signature_assets;
  v_job   uuid;
begin
  v_inv := public.cnda_prepare_case('01', 'Test — attestation de l''assuré');

  -- ÉPREUVE NÉGATIVE : sans attestation, la validation est refusée. Le motif
  -- exact dépend de l'ordre des contrôles — la ville de signature vient avant —
  -- d'où un refus asserté sans pincer le HINT, complété par le contrôle précis.
  assert test.raises(format('select public.validate_invoice(%L)', v_inv.id)),
    'Sans attestation de l''assuré, la validation doit être refusée.';
  assert exists (select 1 from public.b2_invoice_readiness(v_inv.id) r
                  where r.code = 'invoice.insured_signature_missing' and r.severity = 'error'),
    'Le contrôle de la signature de l''assuré doit être levé et bloquant.';

  -- Les refus propres à la fonction.
  v_asset := public.register_signature_asset('attestation_patient', repeat('a', 64), 1024);
  assert test.raises(
      format('select public.sign_invoice_as_insured(%L, %L, true, ''Grenoble'')', v_inv.id, v_asset.id),
      'contradictory_signature'),
    'Signer et se déclarer dans l''impossibilité de signer ne peut pas coexister.';
  assert test.raises(
      format('select public.sign_invoice_as_insured(%L, null, false, ''Grenoble'')', v_inv.id),
      'missing_insured_signature'),
    'Sans tracé ni impossibilité, la fonction doit refuser.';
  assert test.raises(
      format('select public.sign_invoice_as_insured(%L, null, true, '''')', v_inv.id),
      'missing_attestation_city'),
    'Le lieu de l''attestation de l''assuré est obligatoire.';

  -- Le chemin complet, tel que l'écran de préparation l'enchaîne.
  select it.transport_job_id into v_job
    from public.invoice_transports it where it.invoice_id = v_inv.id limit 1;
  perform public.attest_transport(v_job, 'Grenoble', date '2025-07-01', null, true, false);
  perform public.sign_invoice_as_insured(v_inv.id, null, true, 'Grenoble', date '2025-07-01');
  v_asset := public.register_signature_asset('signature_transporteur', repeat('b', 64), 1024);
  perform public.sign_invoice_as_carrier(v_inv.id, v_asset.id, 'Grenoble');
  perform public.apply_invoice_pricing(v_inv.id);

  assert (select attestation_city from public.invoices where id = v_inv.id) = 'Grenoble',
    'Le lieu de l''attestation de l''assuré doit être enregistré.';
  assert (select attestation_on from public.invoices where id = v_inv.id) = date '2025-07-01',
    'La date de l''attestation de l''assuré doit être celle du transport.';
  assert not exists (select 1 from public.b2_invoice_readiness(v_inv.id) r where r.severity = 'error'),
    'Après attestation et signatures, plus aucun contrôle bloquant ne doit rester.';

  -- ÉPREUVE POSITIVE : la validation passe et fige la facture.
  v_inv := public.validate_invoice(v_inv.id);
  assert v_inv.validated_at is not null,
    'Une facture dont l''attestation est complète doit pouvoir être validée.';

  -- Et une facture figée n'accepte plus d'attestation.
  assert test.raises(
      format('select public.sign_invoice_as_insured(%L, null, true, ''Grenoble'')', v_inv.id),
      'invoice_frozen'),
    'Une facture validée est immuable, y compris pour son attestation.';
end
$$;

reset role;
rollback;

\echo '   ok'
