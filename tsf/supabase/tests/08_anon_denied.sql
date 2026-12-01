\echo '-- 08 : aucun accès anonyme aux données métier'

begin;
set local role anon;

do $$
declare
  t text;
begin
  foreach t in array array[
    'companies', 'profiles', 'company_activities', 'patients',
    'shared_transport_groups', 'transport_jobs', 'prescriptions', 'invoices',
    'transmission_batches', 'transmission_batch_invoices', 'noemie_returns',
    -- Tables introduites pour le 606b. Elles portent des NIR, des données de
    -- droits et des instantanés complets : leur fermeture à anon compte au
    -- moins autant que celle des tables d'origine.
    'insureds', 'prescribers', 'drivers', 'vehicles', 'company_tariffs',
    'invoice_transports', 'invoice_lines', 'b2_invoice_snapshots',
    'invoice_documents',
    -- Signatures et attestations : elles portent des tracés manuscrits et le
    -- consentement de l'assuré.
    'signature_assets', 'transport_attestations',
    -- Fichiers B2 produits : ils portent NIR, montants et identifiants.
    'transmission_files'
  ]
  loop
    assert test.raises(format('select 1 from public.%I limit 1', t)),
      format('La table %s est lisible sans authentification.', t);
    assert test.raises(format('delete from public.%I', t)),
      format('La table %s est modifiable sans authentification.', t);
  end loop;

  -- La vue ne doit pas non plus servir de porte dérobée.
  assert test.raises('select 1 from public.prescriptions_with_state limit 1'),
    'La vue des prescriptions est lisible sans authentification.';

  -- Les RPC métier sont fermées à anon.
  --
  -- On vérifie le PRIVILÈGE, pas seulement qu'un appel échoue : une fonction
  -- appelable par anon mais qui plante à l'intérieur passerait un test « ça
  -- lève une erreur », tout en laissant la porte ouverte.
  foreach t in array array[
    'public.dashboard_summary()',
    'public.complete_registration(text,text,text,text,text,text,text,text,text,public.activity_type[])',
    'public.next_invoice_number(public.invoice_kind)',
    'public.transition_invoice(uuid,public.invoice_status)',
    'public.create_transmission_batch(uuid[])',
    'public.set_transmission_batch_status(uuid,public.batch_status)',
    'public.register_noemie_return(text,public.noemie_status,uuid,uuid,text)',
    'public.prescription_state(date,boolean)',
    'public.set_invoice_transports(uuid,uuid[])',
    'public.effective_tariff(public.invoice_line_code,date)',
    'public.b2_invoice_readiness(uuid)',
    'public.b2_invoice_payload(uuid)',
    'public.validate_invoice(uuid,text,date)',
    'public.register_invoice_document(uuid,public.invoice_document_kind,smallint,text,smallint,bigint)',
    'public.register_signature_asset(public.signature_asset_kind,text,bigint)',
    'public.attest_transport(uuid,text,date,uuid,boolean,boolean)',
    'public.sign_invoice_as_carrier(uuid,uuid,text,timestamptz)',
    'public.compute_invoice_pricing(uuid)',
    'public.apply_invoice_pricing(uuid)',
    'public.b2_tracer_acts(uuid)',
    'public.b2_flow(uuid)',
    'public.build_b2_file(uuid)',
    'public.applicable_tariff(uuid,date)'
  ]
  loop
    assert not has_function_privilege('anon', t, 'execute'),
      format('anon peut exécuter %s.', t);
  end loop;

  assert test.raises($q$select public.dashboard_summary()$q$),
    'dashboard_summary() est appelable sans authentification.';
  assert test.raises($q$select public.validate_invoice('70000000-0000-0000-0000-000000000090')$q$),
    'validate_invoice() est appelable sans authentification.';
  assert test.raises($q$select public.b2_invoice_payload('70000000-0000-0000-0000-000000000090')$q$),
    'b2_invoice_payload() est appelable sans authentification.';
  assert test.raises(
    $q$select public.complete_registration('X','98765432100019','r','75001','P','A','B','',null,
        array['taxi']::public.activity_type[])$q$),
    'complete_registration() est appelable sans authentification.';

  -- Seule exception voulue et documentée : la résolution du login court, qui
  -- doit fonctionner avant toute session.
  assert has_function_privilege('anon', 'public.email_for_username(text)', 'execute'),
    'La résolution du login court doit rester accessible à anon.';
  assert public.email_for_username('demo') = 'demo@tsf.fr',
    'La résolution du login court ne fonctionne pas pour anon.';
  assert public.email_for_username('inconnu') is null,
    'La résolution du login court renvoie une valeur pour un pseudo inexistant.';
  assert public.email_for_username('DEMO') = 'demo@tsf.fr',
    'La résolution du login court doit être insensible à la casse.';
end
$$;

reset role;
rollback;
\echo '   ok'
