\echo '-- 11 : document B2 produit (empreinte, chemin, isolation)'

begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_ready   constant uuid := '70000000-0000-0000-0000-000000000090';
  c_other   constant uuid := '71000000-0000-0000-0000-000000000001';  -- société B
  c_digest  constant text := repeat('a', 64);
  c_digest2 constant text := repeat('b', 64);
  v_doc     public.invoice_documents;
  v_count   integer;
begin
  -- Un PDF ne peut pas exister avant que la facture soit figée : sinon il ne
  -- correspondrait à aucun instantané et ne prouverait rien.
  assert test.raises(format(
    $q$select public.register_invoice_document('%s', 'principal', 1::smallint, '%s', 2::smallint, 12345::bigint)$q$,
    c_ready, c_digest), 'invoice_not_validated'),
    'Un document a pu être déclaré sur une facture non validée.';

  perform public.validate_invoice(c_ready);

  v_doc := public.register_invoice_document(c_ready, 'principal', 1::smallint, c_digest, 2::smallint, 12345::bigint);

  -- Le chemin est construit côté serveur et commence par la société : la
  -- future policy Storage pourra isoler sur ce seul préfixe.
  assert v_doc.storage_path like c_company::text || '/%',
    format('Le chemin du document ne commence pas par la société : %s', v_doc.storage_path);
  assert v_doc.storage_path like '%/F-%',
    'Le chemin du document ne cite pas le numéro de facture.';
  assert v_doc.sha256 = c_digest, 'L''empreinte n''a pas été enregistrée telle quelle.';

  -- Rejouer l'enregistrement ne duplique pas le feuillet.
  v_doc := public.register_invoice_document(c_ready, 'principal', 1::smallint, c_digest, 2::smallint, 12345::bigint);
  select count(*) into v_count from public.invoice_documents where invoice_id = c_ready;
  assert v_count = 1, format('Un feuillet dupliqué : %s ligne(s) pour un seul document.', v_count);

  -- Une régénération produisant une empreinte différente écrase l'ancienne :
  -- c'est le signe que le moteur de rendu a changé, et l'écart doit être visible.
  v_doc := public.register_invoice_document(c_ready, 'principal', 1::smallint, c_digest2, 2::smallint, 12999::bigint);
  assert v_doc.sha256 = c_digest2, 'L''empreinte n''a pas été mise à jour.';

  -- Les annexes se numérotent, le feuillet principal reste unique.
  perform public.register_invoice_document(c_ready, 'annexe', 1::smallint, c_digest, 1::smallint, 4096::bigint);
  perform public.register_invoice_document(c_ready, 'annexe', 2::smallint, c_digest2, 1::smallint, 4096::bigint);
  select count(*) into v_count from public.invoice_documents where invoice_id = c_ready;
  assert v_count = 3, format('Trois feuillets attendus, obtenu %s.', v_count);

  -- Une empreinte qui n'en est pas une est refusée avant toute écriture.
  assert test.raises(format(
    $q$select public.register_invoice_document('%s', 'annexe', 3::smallint, 'pas-une-empreinte', 1::smallint, 10::bigint)$q$,
    c_ready), 'invalid_digest'),
    'Une empreinte malformée a été acceptée.';

  -- La facture d'une autre société est simplement introuvable.
  assert test.raises(format(
    $q$select public.register_invoice_document('%s', 'principal', 1::smallint, '%s', 1::smallint, 10::bigint)$q$,
    c_other, c_digest), 'invoice_not_found'),
    'Un document a pu être rattaché à la facture d''une autre société.';

  -- L'écriture directe reste fermée : le passage par la RPC est la seule voie.
  assert test.raises(format($q$
    insert into public.invoice_documents
      (invoice_id, company_id, kind, sheet_number, storage_path, sha256, page_count, byte_size)
    values ('%s', '%s', 'principal', 9, '%s/faux.pdf', '%s', 1, 10)
  $q$, c_ready, c_company, c_company, c_digest)),
    'Un document a pu être inséré directement, sans passer par la RPC.';

  assert test.raises(format($q$
    insert into public.b2_invoice_snapshots (invoice_id, company_id, payload)
    values ('%s', '%s', '{}'::jsonb)
  $q$, '70000000-0000-0000-0000-000000000091', c_company)),
    'Un instantané a pu être inséré directement, sans passer par la validation.';
end
$$;

reset role;
rollback;

-- Le contenu d'un document reste invisible depuis une autre société.
begin;
set local role authenticated;
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;
do $$
begin
  assert (select count(*) from public.invoice_documents) = 0,
    'Une société voit les documents d''une autre société.';
end
$$;
reset role;
rollback;
\echo '   ok'
