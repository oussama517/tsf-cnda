\echo '-- 41 : numéro émetteur sur 14 chiffres — type 000, sujet et type 999 identiques'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le 15/09/2026, le premier envoi de la campagne VALID-PTV-001 a été rejeté
-- par le frontal de Validation : SERVICE/REJET_SMTP, code 1062 — le sujet
-- portait « IR/992521013/… », neuf chiffres là où ETS-DT-001 en veut quatorze.
-- Le type 000 portait « 992521013 » suivi d'espaces : non numérique, donc 2111
-- dès le sujet corrigé.
--
-- Ce test fixe les quatre règles d'ETS-DT-001 que le frontal applique :
--   1062  sujet : 2e sous-champ sur 14 caractères ;
--   2111  type 000 : numéro d'émetteur numérique ;
--   2112  type 000 : identique au sujet ;
--   2211  type 999 : identique au type 000 ;
-- et vérifie que le test technique CNDA (XXXXXXXXXXXXXX → 2111) garde ses X,
-- et qu'un fichier resté à l'ancien format ne peut plus partir.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_inv     public.invoices;
  v_bat     public.transmission_batches;
  v_contenu text;
  v_head    text;
  v_fin     text;
  v_attendu text;
  v_env     record;
  v_tech    record;
begin
  v_inv := public.cnda_prepare_case('03', 'Suite 41 — numéro émetteur');
  perform public.transition_invoice(v_inv.id, 'a_facturer');
  v_bat := public.create_transmission_batch(array[v_inv.id]);
  perform public.build_b2_file(v_bat.id);

  select f.content into v_contenu from public.transmission_files f where f.batch_id = v_bat.id;
  v_head := split_part(v_contenu, E'\n', 1);
  select l into v_fin from unnest(string_to_array(v_contenu, E'\n')) l where left(l, 3) = '999';

  select lpad(regexp_replace(coalesce(nullif(btrim(coalesce(c.b2_emitter_number, '')), ''), c.am_number),
                             '[^0-9]', '', 'g'), 14, '0')
    into v_attendu
  from public.companies c where c.id = app.current_company_id();

  assert substring(v_head from 6 for 14) ~ '^[0-9]{14}$',
    format('2111 : le numéro d''émetteur du type 000 doit être numérique sur 14 positions, lu « %s ».',
           substring(v_head from 6 for 14));
  assert substring(v_head from 6 for 14) = v_attendu,
    format('Cadré à droite, complété de zéros : attendu %s, lu %s.', v_attendu, substring(v_head from 6 for 14));
  assert substring(v_fin from 6 for 14) = substring(v_head from 6 for 14),
    '2211 : le type 999 porte le même numéro émetteur que le type 000.';

  select * into v_env from public.b2_smtp_envelope(v_bat.id);
  assert v_env.exercice = substring(v_head from 6 for 14),
    format('2112 : l''exercice du sujet (%s) est le numéro émetteur du type 000.', v_env.exercice);
  assert v_env.subject ~ '^IR/[0-9]{14}/[0-9]{19}/[0-9]{5}$',
    format('1062 : sujet « %s » hors du profil IR/14/19/5.', v_env.subject);

  select * into v_tech from public.b2_technical_test_file(v_bat.id);
  assert substring(split_part(v_tech.content, E'\n', 1) from 6 for 14) = repeat('X', 14),
    'Le test technique CNDA garde ses XXXXXXXXXXXXXX : sans eux, pas de 2111.';

  perform set_config('t41.lot', v_bat.id::text, true);
end
$$;

-- Un fichier produit AVANT le correctif — émetteur suivi d'espaces — ne doit
-- plus pouvoir partir. Le contenu est immuable : la seule façon de reproduire
-- l'ancien format est de lever les déclencheurs, le temps de cette transaction.
reset role;
set local session_replication_role = replica;
update public.transmission_files
   set content = overlay(content placing rpad('992521013', 14, ' ') from 6 for 14)
 where batch_id = current_setting('t41.lot')::uuid;
set local session_replication_role = origin;
set local role authenticated;

do $$
begin
  assert test.raises(format('select * from public.b2_smtp_envelope(%L)', current_setting('t41.lot')),
                     'smtp_subject_exercice_format'),
    'Un fichier à l''ancien format serait rejeté (1062, 2111) : l''enveloppe doit le refuser.';
end
$$;
rollback;
