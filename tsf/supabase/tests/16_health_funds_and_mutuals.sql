\echo '-- 16 : référentiels de caisses et de mutuelles'

-- ---------------------------------------------------------------------------
-- Le jeu de démonstration est acheminé par le référentiel, plus par un libellé.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  r       record;
begin
  assert (select count(*) from public.health_funds) = 1,
    'La caisse de démonstration est absente.';
  assert (select count(*) from public.mutuals) = 1,
    'La mutuelle de démonstration est absente.';

  select * into r from app.invoice_routing(c_ready);

  -- Les codes du mémento CNDA, résolus depuis la caisse et non depuis la fiche
  -- du bénéficiaire : c'est ce qui rend l'acheminement partageable entre
  -- plusieurs patients d'une même caisse.
  assert r.grand_regime = '01', format('Grand régime attendu 01, obtenu %s.', r.grand_regime);
  assert r.caisse = '348', format('Caisse attendue 348, obtenue %s.', r.caisse);
  assert r.centre = '9881', format('Centre attendu 9881, obtenu %s.', r.centre);
  assert r.supports_teletransmission, 'La caisse de démonstration devrait être télétransmissible.';
  assert r.contract_type = '07', format('Type de contrat OC attendu 07, obtenu %s.', r.contract_type);
  assert r.oc_number = 'OC0000001', format('Numéro OC attendu, obtenu %s.', r.oc_number);
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Sans caisse rattachée, l'acheminement retombe sur le bénéficiaire.
--
-- C'est le filet de sécurité des fiches antérieures au référentiel : il doit
-- fonctionner, mais ne pas masquer l'absence de rattachement.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  r       record;
begin
  update public.prescriptions set health_fund_id = null, mutual_id = null
   where id = '60000000-0000-0000-0000-000000000002';

  select * into r from app.invoice_routing(c_ready);

  assert r.health_fund_id is null, 'Une caisse a été résolue alors qu''aucune n''est rattachée.';
  assert r.caisse = '348',
    format('Le repli sur les codes du bénéficiaire a échoué : %s.', r.caisse);
  -- Sans mutuelle, les zones OC restent VIDES plutôt que d'hériter d'une
  -- valeur : une facture qui déclarerait un organisme complémentaire absent
  -- serait fausse.
  assert r.oc_number = '', format('Numéro OC inattendu : %s.', r.oc_number);
  assert r.contract_type = '', format('Type de contrat OC inattendu : %s.', r.contract_type);
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Le type 2 du fichier B2 porte l'acheminement et l'organisme complémentaire.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  c_batch constant uuid := '80000000-0000-0000-0000-0000000000fd';
  v_type2 text;
begin
  delete from public.transmission_batch_invoices where invoice_id = c_ready;
  insert into public.transmission_batches (id, company_id, number, status, prepared_at)
  values (c_batch, '10000000-0000-0000-0000-000000000001', 'LOT-2026-097', 'prepare', now());
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_batch, c_ready, '10000000-0000-0000-0000-000000000001', 'prepare');

  select content into v_type2 from public.b2_flow(c_batch) where record_type = '2';

  -- Positions confirmées contre la norme de juin 2007.
  assert substring(v_type2 from 49 for 2) = '01',
    format('Grand régime en 49-50 : %s.', substring(v_type2 from 49 for 2));
  assert substring(v_type2 from 51 for 3) = '348',
    format('Caisse en 51-53 : %s.', substring(v_type2 from 51 for 3));
  assert substring(v_type2 from 54 for 4) = '9881',
    format('Centre en 54-57 : %s.', substring(v_type2 from 54 for 4));

  -- Ces deux zones étaient laissées à blanc avant le référentiel.
  assert substring(v_type2 from 117 for 2) = '07',
    format('Type de contrat OC en 117-118 : %s.', substring(v_type2 from 117 for 2));
  assert btrim(substring(v_type2 from 119 for 10)) = 'OC0000001',
    format('Numéro OC en 119-128 : %s.', substring(v_type2 from 119 for 10));
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Isolation : une société ne voit ni ne rattache le référentiel d'une autre.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;

do $$
begin
  assert (select count(*) from public.health_funds) = 0,
    'La société B voit les caisses de la société A.';
  assert (select count(*) from public.mutuals) = 0,
    'La société B voit les mutuelles de la société A.';

  -- La clé étrangère est COMPOSITE : rattacher la caisse d'une autre société
  -- est refusé par le schéma, pas seulement rendu invisible par la RLS.
  assert test.raises(
    $q$insert into public.health_funds (company_id, name)
       values ('10000000-0000-0000-0000-000000000001', 'Caisse volée')$q$
  ), 'Une société a pu créer une caisse chez une autre.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Les codes d'acheminement sont contrôlés à l'écriture.
--
-- Un code de longueur fausse ne se voit qu'au rejet du fichier entier par le
-- serveur Frontal, sans message exploitable : il faut le refuser ici.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
begin
  assert test.raises(format(
    $q$insert into public.health_funds (company_id, name, grand_regime)
       values ('%s', 'Caisse mal codée', '1')$q$, c_company)),
    'Un grand régime à un chiffre a été accepté.';

  assert test.raises(format(
    $q$insert into public.health_funds (company_id, name, caisse)
       values ('%s', 'Caisse mal codée', '34')$q$, c_company)),
    'Une caisse à deux chiffres a été acceptée.';

  assert test.raises(format(
    $q$insert into public.health_funds (company_id, name, centre)
       values ('%s', 'Caisse mal codée', '98')$q$, c_company)),
    'Un centre à deux chiffres a été accepté.';

  assert test.raises(format(
    $q$insert into public.health_funds (company_id, name) values ('%s', '   ')$q$, c_company)),
    'Une caisse sans nom a été acceptée.';

  -- Le même organisme ne s'enregistre pas deux fois : c'est ce qui rendra le
  -- regroupement des lots par caisse sans ambiguïté.
  assert test.raises(format(
    $q$insert into public.health_funds (company_id, name, grand_regime, caisse, centre)
       values ('%s', 'Doublon', '01', '348', '9881')$q$, c_company)),
    'Le même organisme a pu être enregistré deux fois.';
end
$$;

reset role;
rollback;

\echo '   ok'
