\echo '-- 10 : facture B2 (complétude, figement, immuabilité, annexe)'

-- ---------------------------------------------------------------------------
-- Contrôle de complétude : chaque manque désigne la fiche à corriger.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready   constant uuid := '70000000-0000-0000-0000-000000000090';  -- complète (seed B2)
  c_bare    constant uuid := '70000000-0000-0000-0000-000000000091';  -- sans transport
  c_leg1    constant uuid := '50000000-0000-0000-0000-000000000002';
  v_count   integer;
  v_kinds   text[];
begin
  select count(*) into v_count from public.b2_invoice_readiness(c_ready);
  assert v_count = 0,
    format('La facture du jeu de démonstration devrait être complète, %s manque(s) signalé(s).', v_count);

  -- Une facture sans trajet s'arrête au premier manque : détailler la suite
  -- n'aurait aucun sens tant qu'aucun transport n'est rattaché.
  select array_agg(r.code) into v_kinds from public.b2_invoice_readiness(c_bare) r;
  assert v_kinds = array['invoice.no_transport'],
    format('Manques attendus pour une facture nue : invoice.no_transport, obtenu %s.', v_kinds);

  -- Chaque manque porte la fiche source, ce qui permet d'y renvoyer
  -- l'utilisateur sans perdre le brouillon.
  update public.transport_jobs set driver_id = null, vehicle_id = null where id = c_leg1;

  select array_agg(distinct r.source_module order by r.source_module) into v_kinds
  from public.b2_invoice_readiness(c_ready) r;
  assert v_kinds @> array['transport'],
    format('Le manque de conducteur devrait pointer la fiche transport, obtenu %s.', v_kinds);

  assert (select count(*) from public.b2_invoice_readiness(c_ready)
          where source_id = c_leg1) >= 2,
    'Les manques ne désignent pas le transport concerné.';

  -- Une facture libre n'est pas un 606b : rien ne lui est réclamé.
  assert (select count(*) from public.b2_invoice_readiness('70000000-0000-0000-0000-000000000018')) = 0,
    'Une facture libre est soumise au contrôle de complétude du 606b.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Validation refusée tant qu'un champ manque.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
  v_frozen boolean;
begin
  update public.patients set nir = null
   where id = '30000000-0000-0000-0000-000000000002';

  -- Le manque est détecté, et il bloque.
  assert exists (
    select 1 from public.b2_invoice_readiness(c_ready)
    where code = 'patient.nir_missing' and severity = 'error'
  ), 'Un NIR absent n''est pas signalé comme bloquant.';

  -- Sur une base persistante, la facture de démonstration a pu être figée par
  -- une exécution antérieure — les tests d'intégration iOS le font, et le
  -- figement est irréversible par conception. On n'éprouve donc le refus de
  -- validation que si la facture est encore un brouillon ; en mode shim, où la
  -- base est neuve à chaque exécution, c'est toujours le cas.
  select validated_at is not null into v_frozen
  from public.invoices where id = c_ready;

  if not v_frozen then
    assert test.raises(
      format($q$select public.validate_invoice('%s')$q$, c_ready),
      'invoice_incomplete'
    ), 'Une facture incomplète a été validée.';

    assert not exists (select 1 from public.b2_invoice_snapshots where invoice_id = c_ready),
      'Un instantané a été écrit malgré l''échec de la validation.';
  else
    raise notice 'Facture de démonstration déjà figée : refus de validation non éprouvé sur cette base.';
  end if;
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Figement : instantané, idempotence, immuabilité.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_ready   constant uuid := '70000000-0000-0000-0000-000000000090';
  v_invoice public.invoices;
  v_again   public.invoices;
  v_payload jsonb;
  v_total   bigint;
begin
  v_invoice := public.validate_invoice(c_ready);
  assert v_invoice.validated_at is not null, 'La facture n''a pas été figée.';
  assert v_invoice.status = 'a_facturer', 'La facture validée n''est pas « à facturer ».';
  -- La ville de signature vient de la société : elle n'est jamais ressaisie.
  assert v_invoice.signed_city = 'Paris',
    format('Ville de signature attendue « Paris », obtenue « %s ».', v_invoice.signed_city);

  -- Idempotence : rejouer après un échec réseau ne refige pas.
  v_again := public.validate_invoice(c_ready, 'Lyon', current_date - 1);
  assert v_again.validated_at = v_invoice.validated_at,
    'Une seconde validation a modifié l''instant du figement.';
  assert v_again.signed_city = 'Paris',
    'Une seconde validation a réécrit la ville de signature.';
  assert (select count(*) from public.b2_invoice_snapshots where invoice_id = c_ready) = 1,
    'Une seconde validation a créé un second instantané.';

  -- L'instantané est complet et ses totaux se recoupent exactement.
  select payload into v_payload
  from public.b2_invoice_snapshots where invoice_id = c_ready;

  assert v_payload #>> '{form_version}' = '606b-09/2025',
    'La version du formulaire n''est pas enregistrée dans l''instantané.';
  assert jsonb_array_length(v_payload -> 'transports') = 2,
    'L''instantané ne contient pas les deux trajets facturés.';
  assert jsonb_array_length(v_payload -> 'lines') = 5,
    'L''instantané ne contient pas les cinq lignes de tarification.';
  assert v_payload #>> '{transports,0,vehicle,ads_number}' is not null,
    'Le numéro ADS n''est pas figé dans l''instantané.';
  assert v_payload #>> '{prescription,prescriber,rpps}' is not null,
    'Le RPPS du prescripteur n''est pas figé dans l''instantané.';

  v_total := (v_payload #>> '{totals,base_cents}')::bigint;
  assert v_total = (v_payload #>> '{totals,organisme_cents}')::bigint
                 + (v_payload #>> '{totals,insured_cents}')::bigint,
    'Les parts organisme et assuré ne se recoupent pas avec la dépense réelle.';
  assert v_total = v_invoice.amount_cents,
    format('Le total de l''instantané (%s) diffère du montant de la facture (%s).',
           v_total, v_invoice.amount_cents);

  -- Le contenu est verrouillé, le statut reste libre d'évoluer.
  assert test.raises(
    format($q$update public.invoices set title = 'Modifiée' where id = '%s'$q$, c_ready),
    'invoice_frozen'
  ), 'Le contenu d''une facture validée a pu être modifié.';

  assert test.raises(
    format($q$update public.invoices set amount_cents = 1 where id = '%s'$q$, c_ready),
    'invoice_frozen'
  ), 'Le montant d''une facture validée a pu être modifié.';

  assert test.raises(
    format($q$delete from public.invoices where id = '%s'$q$, c_ready),
    'invoice_frozen'
  ), 'Une facture validée a pu être supprimée.';

  v_invoice := public.transition_invoice(c_ready, 'envoyee');
  assert v_invoice.status = 'envoyee',
    'Une facture validée ne peut plus changer de statut.';

  -- La périphérie est verrouillée elle aussi, sans quoi l'immuabilité serait
  -- contournable par les lignes ou les trajets.
  assert test.raises(format($q$
    insert into public.invoice_lines (invoice_id, company_id, code, base_cents, organisme_cents)
    values ('%s', '10000000-0000-0000-0000-000000000001', 'kxn', 100, 100)
  $q$, c_ready), 'invoice_frozen'),
    'Une ligne a pu être ajoutée à une facture validée.';

  assert test.raises(
    format($q$delete from public.invoice_lines where invoice_id = '%s'$q$, c_ready),
    'invoice_frozen'
  ), 'Les lignes d''une facture validée ont pu être supprimées.';

  assert test.raises(format($q$
    delete from public.invoice_transports where invoice_id = '%s'
  $q$, c_ready), 'invoice_frozen'),
    'Les trajets d''une facture validée ont pu être détachés.';

  -- L'instantané lui-même ne se réécrit pas. Depuis l'application, la barrière
  -- est le privilège : `authenticated` n'a que SELECT sur cette table, la
  -- requête est donc refusée avant même d'atteindre le trigger.
  assert test.raises(format($q$
    update public.b2_invoice_snapshots set payload = '{}'::jsonb where invoice_id = '%s'
  $q$, c_ready)), 'Un instantané a pu être réécrit depuis l''application.';

  assert test.raises(format($q$
    delete from public.b2_invoice_snapshots where invoice_id = '%s'
  $q$, c_ready)), 'Un instantané a pu être supprimé depuis l''application.';
end
$$;

-- La même garantie doit tenir SANS le filet des privilèges : c'est le trigger,
-- et non la seule RLS, qui rend l'instantané immuable. On repasse donc
-- propriétaire de la table pour l'éprouver.
reset role;

do $$
declare
  c_ready constant uuid := '70000000-0000-0000-0000-000000000090';
begin
  assert test.raises(format($q$
    update public.b2_invoice_snapshots set payload = '{}'::jsonb where invoice_id = '%s'
  $q$, c_ready), 'snapshot_immutable'),
    'Un instantané a pu être réécrit par un rôle privilégié.';

  assert test.raises(format($q$
    delete from public.b2_invoice_snapshots where invoice_id = '%s'
  $q$, c_ready), 'snapshot_immutable'),
    'Un instantané a pu être supprimé par un rôle privilégié.';
end
$$;

rollback;

-- ---------------------------------------------------------------------------
-- Agrégation des trajets : totaux dérivés, unicité, bénéficiaire unique.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_target  constant uuid := '70000000-0000-0000-0000-000000000091';
  c_leg1    constant uuid := '50000000-0000-0000-0000-000000000002';  -- Jean Dupont
  c_leg2    constant uuid := '50000000-0000-0000-0000-000000000005';  -- Jean Dupont
  c_other   constant uuid := '50000000-0000-0000-0000-000000000001';  -- Claire Martin
  v_invoice public.invoices;
  v_ids     uuid[];
begin
  -- Un trajet déjà facturé par une facture active ne peut pas l'être deux fois.
  assert test.raises(format($q$select public.set_invoice_transports('%s', array['%s']::uuid[])$q$,
                            c_target, c_leg1)),
    'Un même trajet a pu être rattaché à deux factures actives.';

  -- Une facture couvre un seul bénéficiaire : le formulaire n'en prévoit qu'un.
  assert test.raises(format($q$select public.set_invoice_transports('%s', array['%s','%s']::uuid[])$q$,
                            c_target, c_other,
                            '50000000-0000-0000-0000-000000000003'),
                     'multiple_beneficiaries'),
    'Une facture a pu agréger les trajets de deux bénéficiaires.';

  -- Cas nominal, et idempotence.
  v_invoice := public.set_invoice_transports(c_target, array[c_other]::uuid[]);
  assert v_invoice.trip_count = 1,
    format('trip_count attendu 1, obtenu %s.', v_invoice.trip_count);
  assert v_invoice.transport_job_id = c_other,
    'Le trajet principal n''a pas été reporté sur la facture.';

  v_invoice := public.set_invoice_transports(c_target, array[c_other]::uuid[]);
  assert v_invoice.trip_count = 1, 'Le rejeu a modifié le nombre de trajets.';

  -- Détacher relâche le trajet, qui redevient facturable.
  v_invoice := public.set_invoice_transports(c_target, '{}'::uuid[]);
  assert v_invoice.trip_count = 0, 'Le détachement n''a pas remis trip_count à zéro.';
  assert v_invoice.transport_job_id is null,
    'Le trajet principal est resté rattaché après détachement.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Totaux dérivés et annexe.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  c_target  constant uuid := '70000000-0000-0000-0000-000000000091';
  v_row     public.invoices;
begin
  -- Tant qu'aucune ligne n'existe, le montant saisi est conservé tel quel :
  -- la bascule vers les lignes ne réécrit rien rétroactivement.
  select * into v_row from public.invoices where id = c_target;
  assert v_row.amount_cents = 8680,
    format('Le montant d''origine devrait être conservé, obtenu %s.', v_row.amount_cents);

  insert into public.invoice_lines (invoice_id, company_id, code, base_cents, organisme_cents, insured_cents)
  values (c_target, c_company, 'fx', 2400, 1560, 840);

  select * into v_row from public.invoices where id = c_target;
  assert v_row.amount_cents = 2400,
    format('Le montant devrait suivre les lignes (2400), obtenu %s.', v_row.amount_cents);

  insert into public.invoice_lines (invoice_id, company_id, code, base_cents, organisme_cents, insured_cents)
  values (c_target, c_company, 'pea', 600, 600, 0);

  select * into v_row from public.invoices where id = c_target;
  assert v_row.amount_cents = 3000,
    format('Le montant devrait valoir 3000, obtenu %s.', v_row.amount_cents);

  -- Le déséquilibre entre dépense réelle et parts est refusé en centimes.
  assert test.raises(format($q$
    insert into public.invoice_lines (invoice_id, company_id, code, base_cents, organisme_cents, insured_cents)
    values ('%s', '%s', 'sx1', 500, 300, 100)
  $q$, c_target, c_company)),
    'Une ligne dont les parts ne totalisent pas la dépense réelle a été acceptée.';

  -- Un même code ne figure qu'une fois : la grille a cinq lignes, pas dix.
  assert test.raises(format($q$
    insert into public.invoice_lines (invoice_id, company_id, code, base_cents, organisme_cents)
    values ('%s', '%s', 'fx', 100, 100)
  $q$, c_target, c_company)),
    'Un code de tarification a pu être dupliqué sur une même facture.';

  -- L'annexe se déduit du nombre de trajets, elle ne se saisit pas.
  update public.invoices set trip_count = 2 where id = c_target;
  select * into v_row from public.invoices where id = c_target;
  assert not v_row.has_annex and v_row.annex_sheet_count = 0,
    'Deux trajets tiennent sur la page principale : aucune annexe attendue.';

  update public.invoices set trip_count = 3 where id = c_target;
  select * into v_row from public.invoices where id = c_target;
  assert v_row.has_annex and v_row.annex_sheet_count = 1,
    format('Trois trajets exigent une annexe d''un feuillet, obtenu %s.', v_row.annex_sheet_count);

  update public.invoices set trip_count = 12 where id = c_target;
  select * into v_row from public.invoices where id = c_target;
  assert v_row.annex_sheet_count = 1,
    format('Douze trajets tiennent sur un feuillet d''annexe, obtenu %s.', v_row.annex_sheet_count);

  update public.invoices set trip_count = 13 where id = c_target;
  select * into v_row from public.invoices where id = c_target;
  assert v_row.annex_sheet_count = 2,
    format('Treize trajets exigent deux feuillets, obtenu %s.', v_row.annex_sheet_count);
end
$$;

reset role;
rollback;
\echo '   ok'
