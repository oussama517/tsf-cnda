\echo '-- 28 : familles de retours, parseurs déclarés et routage par la TOD'

-- ---------------------------------------------------------------------------
-- Ce test éprouve surtout une DISCIPLINE : ne rien inventer de ce que
-- l'ETS-DT-003 et la TOD du GIE n'ont pas encore dit, et le dire clairement
-- plutôt que de le taire.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  r      record;
  v_ret  public.return_files;
  v_apres public.return_files;
begin
  -- === Les trois familles, et la quatrième qui n'en est pas une ===========
  assert public.return_category('message_service', '2111') = 'ServiceMessage',
    'Un message de service appartient à la famille ServiceMessage.';
  assert public.return_category('rsp', '531') = 'PaymentReturn531',
    'La référence 531 est un retour de paiement.';
  assert public.return_category('rsp', '900') = 'RejectionReturn900',
    'La référence 900 couvre rejets et signalements.';
  assert public.return_category('inconnu', '') = 'Unknown',
    'Un retour non classé n''appartient à aucune famille : il ne doit pas être rangé de force.';
  -- Un RSP sans référence lisible reste inconnu plutôt que d'être supposé.
  assert public.return_category('rsp', '') = 'Unknown',
    'Un RSP sans référence ne doit pas être présumé être un paiement.';

  -- === Le registre dit ce qui manque, et pourquoi =========================
  assert (select count(*) from public.return_parsing_readiness()) = 3,
    'Trois familles de retours sont déclarées.';
  assert not exists (select 1 from public.return_parsing_readiness() where implemented),
    'Aucun parseur ne doit être annoncé écrit tant que la documentation manque.';
  assert not exists (select 1 from public.return_parsing_readiness()
                      where blocking_document <> 'ETS-DT-003'),
    'Les trois familles attendent le même document, et il est nommé.';
  assert not exists (select 1 from public.return_parsing_readiness() where documented_fields > 0),
    'Aucune zone de retour ne doit être documentée : aucun offset n''est deviné.';

  -- === L'analyse consigne son impuissance, sans perdre le brut ============
  perform public.import_return_file('NOEMIE-531.txt',
    rpad('000', 128) || E'\nRSP DE PAIEMENT');
  select * into v_ret from public.return_files where filename = 'NOEMIE-531.txt';
  assert public.return_category(v_ret.kind, v_ret.reference) = 'PaymentReturn531',
    'Le fichier doit être reconnu comme un retour de paiement.';

  v_apres := public.parse_return_file(v_ret.id);
  assert not v_apres.parsed, 'Aucun parseur n''existe : le retour ne peut pas être analysé.';
  assert v_apres.parse_error_code = 'SPEC_ABSENTE',
    format('Motif attendu SPEC_ABSENTE, obtenu « %s ».', v_apres.parse_error_code);
  assert v_apres.parse_error_message like '%ETS-DT-003%',
    'Le motif doit NOMMER le document qui manque : dans six mois, personne ne s''en souviendra.';
  assert v_apres.content = v_ret.content,
    'Le contenu brut doit survivre à l''analyse, réussie ou non.';

  -- Un retour d'aucune famille se signale autrement, et ne prétend rien.
  perform public.import_return_file('sans-nom.txt', 'contenu libre sans structure');
  select * into v_ret from public.return_files where filename = 'sans-nom.txt';
  v_apres := public.parse_return_file(v_ret.id);
  assert v_apres.parse_error_code = 'FAMILLE_INCONNUE',
    format('Motif attendu FAMILLE_INCONNUE, obtenu « %s ».', v_apres.parse_error_code);

  -- === Le routage ==========================================================
  select * into r from public.tod_routing_readiness();
  assert r.environnement = 'CNDA_TEST',
    'La société de recette est en environnement de test.';
  assert r.centre_informatique = '000',
    format('Les consignes imposent 000 en test, obtenu « %s ».', r.centre_informatique);
  assert r.prete, 'En test, le routage est prêt sans TOD.';
  assert r.message like '%TOD n''est pas consultée%',
    'Le diagnostic doit dire que la TOD ne sert pas en test.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- L'invariant du centre informatique, et le passage en production.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp uuid;
  r      record;
begin
  select id into v_comp from public.companies limit 1;

  -- En test, « 000 » n'est pas une convention : c'est une contrainte. Elle ne
  -- se contourne pas, pas même par un UPDATE direct.
  assert test.raises(format($q$
    update public.companies set b2_centre_informatique = '123' where id = '%s'
  $q$, v_comp)),
    'Le centre informatique a pu quitter 000 en environnement de test.';

  -- En production, il redevient libre — et la TOD prend la main sur le centre.
  update public.companies
     set b2_test_mode = false, b2_agreement_number = 'CNDA20260001',
         b2_centre_informatique = '123'
   where id = v_comp;

  select * into r from public.tod_routing_readiness();
  assert r.environnement = 'PRODUCTION', 'L''environnement doit basculer.';
  assert not r.prete,
    'Une production sans TOD ne doit pas être annoncée prête : la table vient du GIE.';
  assert r.message like '%GIE SESAM-Vitale%',
    'Le diagnostic doit dire où récupérer la TOD.';

  -- L'application ne peut PAS écrire la TOD : elle vient du GIE, pas de la
  -- saisie. Même raisonnement que pour le barème conventionnel.
  assert test.raises($q$
    insert into public.tod_entries (grand_regime, caisse, centre)
    values ('01', '348', '1234')
  $q$),
    'L''application a pu écrire dans la table des organismes.';
end
$$;

reset role;

-- La TOD s'importe côté serveur, avec la clé de service. On l'éprouve donc
-- propriétaire, comme elle sera chargée.
do $$
declare r record;
begin
  perform test.login((select p.id from public.profiles p
                      join public.companies c on c.id = p.company_id
                      where c.id = 'c0000000-0000-0000-0000-000000000001'));

  insert into public.tod_entries (grand_regime, caisse, centre, label, source)
  values ('01', '348', '1234', 'Organisme de démonstration', 'TOD simulée pour test');

  select * into r from public.tod_routing_readiness();
  assert r.prete and r.tod_entries = 1,
    'Une TOD renseignée rend la production prête.';
  assert r.message like '%résolu par la TOD%',
    'Le diagnostic doit dire que la TOD est consultée.';
end
$$;

rollback;

\echo '   ok'
