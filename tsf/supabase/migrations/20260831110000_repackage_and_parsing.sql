-- =============================================================================
-- 20260831110000_repackage_and_parsing
-- La reprise après rejet, et la porte par laquelle un parseur écrira.
-- Rollback : supabase/rollback/20260831110000_repackage_and_parsing.sql
--
-- DEUX MANQUES EN AVAL DU TRANSPORT
--
-- 1. LA REPRISE. Quand un message de service rejette un lot en bloc — et le
--    test technique du cahier en provoque un exprès — il faut le renvoyer. Or
--    « le serveur Frontal archive les lots reçus sur une période de 160 jours.
--    Pendant toute cette période de rétention, il convient de faire évoluer le
--    n° de lot à chaque transmission. » Renvoyer le même lot est donc refusé,
--    et le contrôle avant envoi le dit déjà. Mais rien ne permettait d'en
--    fabriquer un nouveau : les factures restaient prisonnières du lot rejeté.
--
--    Sans cette opération, le jour où le 2111 revient, on est bloqué.
--
-- 2. LE RÉSULTAT D'ANALYSE. Les colonnes `parsed`, `parse_error_code` et
--    `parse_error_message` existent, mais rien ne les écrit — le parseur qui
--    les remplira n'est pas écrit, faute d'ETS-DT-003. Une porte d'écriture
--    contrôlée est posée maintenant : le jour où le parseur arrive, il n'aura
--    rien à inventer sur la façon de rendre son résultat.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- D'où vient un lot de reprise.
--
-- Sans ce lien, un dossier de conformité montrant deux lots pour une même
-- facture ressemble à une double facturation. Avec lui, il montre un rejet et
-- sa correction.
-- ---------------------------------------------------------------------------
alter table public.transmission_batches
  add column if not exists repackaged_from uuid,
  add column if not exists repackage_reason text not null default '';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'transmission_batches_repackaged_from_fk') then
    alter table public.transmission_batches
      add constraint transmission_batches_repackaged_from_fk
      foreign key (repackaged_from, company_id)
      references public.transmission_batches (id, company_id) on delete set null;
  end if;
  -- Un lot ne se remplace pas lui-même : la boucle serait invisible et le
  -- chaînage des reprises deviendrait infini à la lecture.
  if not exists (select 1 from pg_constraint where conname = 'transmission_batches_repackage_not_self') then
    alter table public.transmission_batches
      add constraint transmission_batches_repackage_not_self
      check (repackaged_from is null or repackaged_from <> id);
  end if;
end
$$;

comment on column public.transmission_batches.repackaged_from is
  'Lot que celui-ci remplace après un rejet. Deux lots pour une même facture ne sont pas une double facturation quand ce lien existe.';

-- ---------------------------------------------------------------------------
-- La reprise elle-même.
--
-- Elle REFUSE plus qu'elle n'accepte, et c'est voulu : reprendre un lot qui
-- n'a rien de fautif reviendrait à transmettre deux fois la même facture, ce
-- que le CNDA compte comme une anomalie.
--
--   * un lot jamais transmis se corrige et se reproduit — il n'y a rien à
--     reprendre, seulement un fichier à refaire ;
--   * un lot accepté ne se reprend pas ;
--   * un lot dont la dernière tentative a été acceptée ET qui n'a reçu ni
--     message de service ni RSP de rejet est encore en attente : le reprendre
--     serait précipité.
--
-- POURQUOI LES LIENS SONT RECRÉÉS À LA MAIN
--
-- `create_transmission_batch()` exige des factures « à facturer ». Une facture
-- déjà transmise ne l'est plus, et la faire régresser pour la reprendre
-- réécrirait son histoire. Le nouveau lot reprend donc exactement les factures
-- de l'ancien, dont l'éligibilité a été établie au premier passage.
-- ---------------------------------------------------------------------------
create or replace function public.repackage_batch(
  p_batch_id uuid,
  p_reason   text default ''
)
returns public.transmission_batches
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_old     public.transmission_batches;
  v_statut  text;
  v_number  text;
  v_new     public.transmission_batches;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_old from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  if v_old.sent_at is null then
    raise exception 'a batch that was never transmitted is corrected in place, not repackaged'
      using errcode = '23514', hint = 'batch_never_sent';
  end if;
  if v_old.status = 'accepte' then
    raise exception 'an accepted batch is not repackaged'
      using errcode = '23514', hint = 'batch_accepted';
  end if;

  v_statut := app.batch_teletransmission_status(p_batch_id);
  if v_statut not in ('erreur_transport', 'message_de_service', 'rejet_ou_signalement') then
    raise exception 'this batch has nothing to repackage yet (%)', v_statut
      using errcode = '23514', hint = 'batch_not_rejected';
  end if;

  -- Le lot fautif est clos. Le trigger de synchronisation libère ses factures,
  -- sans quoi l'index d'unicité refuserait de les rattacher ailleurs.
  if v_old.status <> 'rejete' then
    perform public.set_transmission_batch_status(p_batch_id, 'rejete');
  end if;

  -- Un rang de lot NEUF : c'est tout l'objet de l'opération. Le rang le plus
  -- élevé de l'année est repris et incrémenté, comme à la création.
  select 'LOT-' || to_char(now(), 'YYYY') || '-'
         || lpad((coalesce(max(substring(b.number from '[0-9]+$')::int), 0) + 1)::text, 3, '0')
    into v_number
  from public.transmission_batches b
  where b.company_id = v_company
    and b.number ~ ('^LOT-' || to_char(now(), 'YYYY') || '-[0-9]+$');

  insert into public.transmission_batches
    (company_id, number, status, repackaged_from, repackage_reason)
  values (v_company, v_number, 'prepare', p_batch_id,
          left(coalesce(p_reason, ''), 500))
  returning * into v_new;

  insert into public.transmission_batch_invoices
    (batch_id, invoice_id, company_id, batch_status)
  select v_new.id, l.invoice_id, v_company, 'prepare'
  from public.transmission_batch_invoices l
  where l.batch_id = p_batch_id;

  return v_new;
end
$$;

comment on function public.repackage_batch(uuid, text) is
  'Reprend un lot rejeté dans un lot NEUF, portant les mêmes factures et un rang de lot différent — le serveur Frontal refuse un rang déjà reçu pendant ses 160 jours de rétention. Refuse un lot jamais transmis, accepté, ou encore en attente de retour.';

revoke all on function public.repackage_batch(uuid, text) from public, anon;
grant execute on function public.repackage_batch(uuid, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- La porte du parseur.
--
-- Un seul point d'écriture pour le résultat d'analyse, et il impose sa
-- cohérence : une analyse réussie ne porte pas de motif d'échec, une analyse
-- échouée en porte un. Sans cela, `parsed = false` sans explication laisserait
-- croire que le parseur n'a jamais tourné.
--
-- Le jour où ETS-DT-003 arrive, le parseur appelle CECI et rien d'autre. Il n'a
-- ni table à connaître, ni colonne à choisir.
-- ---------------------------------------------------------------------------
create or replace function public.record_return_parsing(
  p_return_file_id uuid,
  p_parsed         boolean,
  p_error_code     text default '',
  p_error_message  text default ''
)
returns public.return_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_row     public.return_files;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  if p_parsed and coalesce(btrim(p_error_code), '') <> '' then
    raise exception 'a successful parsing does not carry a failure code'
      using errcode = '22023', hint = 'parsing_result_inconsistent';
  end if;
  if not p_parsed and coalesce(btrim(p_error_message), '') = '' then
    raise exception 'a failed parsing must say why'
      using errcode = '22023', hint = 'parsing_result_unexplained';
  end if;

  update public.return_files r
     set parsed              = p_parsed,
         parse_error_code    = coalesce(p_error_code, ''),
         parse_error_message = coalesce(p_error_message, '')
   where r.id = p_return_file_id and r.company_id = v_company
  returning * into v_row;

  if not found then
    raise exception 'return file not found'
      using errcode = 'P0002', hint = 'return_file_not_found';
  end if;
  return v_row;
end
$$;

comment on function public.record_return_parsing(uuid, boolean, text, text) is
  'Unique porte d''écriture du résultat d''analyse d''un retour. Le contenu reçu reste intact : seule l''interprétation s''écrit, et elle doit être cohérente — une analyse échouée dit pourquoi.';

revoke all on function public.record_return_parsing(uuid, boolean, text, text) from public, anon;
grant execute on function public.record_return_parsing(uuid, boolean, text, text)
  to authenticated, service_role;
