-- =============================================================================
-- 20260831180000_drop_redundant_test_plan_rows
-- Trois représentations du même fait deviennent deux.
-- Rollback : supabase/rollback/20260831180000_drop_redundant_test_plan_rows.sql
--
-- POURQUOI CETTE SUPPRESSION
--
-- `test_plan_rows()` a été écrite avant la vue `teletransmissions` et avant
-- `cnda_test_plan()`. Les trois répondent depuis à la même question — où en est
-- une facture transmise — à des granularités qui, elles, diffèrent :
--
--   * `teletransmissions` : PAR LOT. Facture, lot, fichier, identification,
--     tentative, retour, statut. C'est le journal.
--   * `cnda_test_plan()`  : PAR CAS DU PLAN. Les vingt-huit lignes du classeur
--     du CNDA, y compris celles qui restent à jouer.
--
-- `test_plan_rows()` est un sous-ensemble strict de la première, à un champ
-- près : le numéro de facturation du PS. Il rejoint donc la vue, et la fonction
-- s'en va — trois endroits où lire un même fait finissent par en donner trois
-- versions, et c'est celui qu'on ne regarde pas qui ment.
-- =============================================================================

-- Le numéro de facturation rejoint la vue. `create or replace view` n'admet
-- d'ajout qu'en fin de liste : d'où sa position, qui n'a pas d'autre raison.
create or replace view public.teletransmissions
with (security_invoker = true)
as
  select
    b.id                as batch_id,
    b.company_id,
    i.id                as invoice_id,
    i.number            as invoice_number,
    b.number            as lot_number,
    f.filename          as b2_filename,
    f.sha256            as b2_sha256,
    btrim(substring(split_part(f.content, E'\n', 1) from 50 for 6)) as b2_file_id,
    b.prepared_at,
    b.sent_at,
    t.transport,
    t.attempt_number,
    t.remote_message_id as smtp_message_id,
    t.error_code,
    t.error_message,
    r.kind              as return_kind,
    r.reference         as return_reference,
    r.received_at       as return_received_at,
    r.parsed            as return_parsed,
    app.batch_teletransmission_status(b.id) as status,
    c.am_number         as ps_number
  from public.transmission_batches b
  join public.transmission_batch_invoices bi on bi.batch_id = b.id
  join public.invoices i on i.id = bi.invoice_id
  join public.companies c on c.id = b.company_id
  left join public.transmission_files f on f.batch_id = b.id
  left join lateral (
    select t.* from public.transmissions t
    where t.batch_id = b.id order by t.attempt_number desc limit 1
  ) t on true
  left join lateral (
    select rf.* from public.return_files rf
    where rf.batch_id = b.id order by rf.received_at desc, rf.created_at desc, rf.id desc limit 1
  ) r on true;

comment on view public.teletransmissions is
  'Journal par lot : facture, numéro de facturation du PS, lot, fichier B2 et son identification, dernière tentative, dernier retour, statut déduit. Vue et non table — les faits vivent dans transmission_batches, transmissions et return_files.';

revoke all on public.teletransmissions from public, anon;
grant select on public.teletransmissions to authenticated, service_role;

drop function if exists public.test_plan_rows();

-- ---------------------------------------------------------------------------
-- LE REGISTRE LÉGER DES RETOURS CESSE D'ÊTRE UNE SECONDE VÉRITÉ
--
-- `noemie_returns` et `register_noemie_return()` datent d'avant `return_files`.
-- Ils enregistrent un NUMÉRO de retour, sans le fichier reçu. Le cahier de test
-- demande l'inverse : « fournir la copie écran montrant la récupération de ce
-- message et son intégration dans le logiciel ». Un numéro saisi à la main ne
-- prouve rien, ne se rattache à rien et ne s'analyse pas.
--
-- La table N'EST PAS SUPPRIMÉE — le jeu de démonstration s'y appuie, et les
-- suites 07 et 08 l'éprouvent. Elle cesse simplement d'être un chemin
-- d'écriture : l'application n'appelle plus cette fonction, et importe le
-- fichier reçu. Le commentaire ci-dessous est là pour qu'un lecteur pressé ne
-- reparte pas du mauvais côté.
-- ---------------------------------------------------------------------------
comment on function public.register_noemie_return(text, public.noemie_status, uuid, uuid, text) is
  'HÉRITÉ. Enregistre un numéro de retour sans le fichier reçu. Pour un retour réel, utiliser public.import_return_file(), qui conserve le brut, le classe et le rattache au lot — c''est lui la pièce du dossier de conformité.';

comment on table public.noemie_returns is
  'HÉRITÉ. Registre léger des retours, sans le fichier. La table de référence est public.return_files, qui conserve le contenu reçu.';
