\echo '-- 45 : les cas non passants NP 01 à NP 03 se saisissent et sont refusés'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le plan de tests Rev6 retient NP 01, NP 02 et NP 03 : aucun flux n'est
-- attendu, seulement le message d'erreur que voit l'utilisateur. Ce fichier
-- saisit chacun par le même chemin que les cas passants — la bibliothèque,
-- puis upsert_b2_invoice_draft() — et vérifie que le refus vient de la RÈGLE
-- du cas, et non d'une donnée qui manquerait par ailleurs : les anomalies de
-- NP 01 et NP 03 sont comparées à celles du cas passant 03, saisi au même
-- stade.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_ref    public.invoices;
  v_np     public.invoices;
  v_codes_ref text[];
  v_extra  text[];
  v_msg    text;
begin
  -- Les trois cas sont au catalogue, sous le code du plan publié.
  assert (select count(*) from public.cnda_case_catalog() c
           where c.case_code in ('NP 01', 'NP 02', 'NP 03') and c.available) = 3,
    'Les trois cas non passants doivent figurer au catalogue, préremplissables en pré-examen.';
  assert (select count(*) from public.cnda_test_cases() t
           join public.cnda_case_library l on l.case_code = t.case_code
          where t.note_code = 'Cas non passant') = 3,
    'Les codes de la bibliothèque doivent être ceux du plan de tests.';

  -- La référence : le cas passant 03, au même stade de saisie.
  v_ref := public.cnda_prepare_case('03', 'Suite 45 — référence');
  select array_agg(distinct r.code order by r.code) into v_codes_ref
    from public.b2_invoice_readiness(v_ref.id) r where r.severity = 'error';

  -- === NP 01 : trajets du jour qui ne s'enchaînent pas ====================
  v_np := public.cnda_prepare_case('NP 01', 'Suite 45 — NP 01');
  select array_agg(distinct r.code order by r.code) into v_extra
    from public.b2_invoice_readiness(v_np.id) r
   where r.severity = 'error' and r.code <> all (coalesce(v_codes_ref, '{}'));
  -- Le chaînage ET le forfait mixte (FORFAIT-001 : Bourgoin -> Valence en FX1, Grenoble -> Bourgoin en FX2).
  assert v_extra = array['invoice.mixed_forfait', 'transport.chain_broken'],
    format('NP 01 doit être bloqué par le chaînage et par le forfait mixte : anomalies propres %s.', v_extra);
  select r.message into v_msg from public.b2_invoice_readiness(v_np.id) r
   where r.code = 'transport.chain_broken';
  assert v_msg = 'Trajets du 01/07/2025 incohérents : celui de 17h00 part de la commune 38185 alors que le précédent a déposé le patient à 26362.',
    format('Message de NP 01 inattendu : %s', v_msg);
  assert test.raises(format($q$select public.validate_invoice('%s')$q$, v_np.id), 'invoice_incomplete'),
    'NP 01 ne doit pas pouvoir être validé.';

  -- === NP 02 : refus du transport partagé en tiers payant =================
  assert test.raises($q$select public.cnda_prepare_case('NP 02', 'Suite 45 — NP 02')$q$,
                     'shared_refusal_excludes_third_party'),
    'NP 02 doit être refusé dès la saisie : le refus du partage fait tomber le tiers payant.';
  assert not exists (select 1 from public.invoices where title = 'Suite 45 — NP 02'),
    'Aucune facture ne doit subsister de la saisie refusée de NP 02.';

  -- === NP 03 : partage refusé, deux malades ===============================
  v_np := public.cnda_prepare_case('NP 03', 'Suite 45 — NP 03');
  select array_agg(distinct r.code order by r.code) into v_extra
    from public.b2_invoice_readiness(v_np.id) r
   where r.severity = 'error' and r.code <> all (coalesce(v_codes_ref, '{}'));
  assert v_extra = array['transport.shared_refusal_conflict'],
    format('NP 03 doit être bloqué par le partage refusé, et par lui seul : anomalies propres %s.', v_extra);
  assert test.raises(format($q$select public.validate_invoice('%s')$q$, v_np.id), 'invoice_incomplete'),
    'NP 03 ne doit pas pouvoir être validé.';

  -- Aucun lot ne se forme d'une facture non validée : aucun flux ne sort.
  assert test.raises(format($q$select public.create_transmission_batch(array['%s']::uuid[])$q$, v_np.id)),
    'Un cas non passant ne doit pas pouvoir entrer dans un lot.';
end
$$;

reset role;
rollback;

\echo '   ok'
