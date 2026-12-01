-- =============================================================================
-- 20260829090300_b2_rls_policies
-- Row Level Security des tables introduites pour le 606b.
-- Rollback : supabase/rollback/20260829090300_b2_rls_policies.sql
--
-- Même principe qu'en 20260828120300 : la société vient du JWT via
-- app.current_company_id(), jamais d'un paramètre client. Sans session, la
-- fonction renvoie NULL, la policy ne vaut pas TRUE, l'accès est refusé.
--
-- Trois niveaux d'écriture, et la raison de chacun :
--
--   * données métier — insureds, prescribers, drivers, vehicles,
--     invoice_transports, invoice_lines : tout membre de la société écrit.
--     Un régulateur ajoute un véhicule ou corrige un assuré au quotidien.
--
--   * paramètre conventionnel — company_tariffs : lecture pour tous, écriture
--     réservée aux administrateurs. MANDATORY_B2_INVOICE.md range les règles
--     tarifaires parmi les données modifiables « uniquement depuis Structure ou
--     Administration par un utilisateur autorisé ».
--
--   * preuve — b2_invoice_snapshots, invoice_documents : LECTURE SEULE, y
--     compris pour un administrateur. Aucune policy d'écriture n'existe et le
--     privilège SQL correspondant n'est pas accordé. Ces tables ne se
--     remplissent que par public.validate_invoice() et
--     public.register_invoice_document(), qui vérifient l'état de la facture.
--     Un instantané librement insérable ne prouverait rien.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Privilèges de base.
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  -- Tables écrites directement par l'application.
  foreach target in array array[
    'insureds', 'prescribers', 'drivers', 'vehicles',
    'company_tariffs', 'invoice_transports', 'invoice_lines'
  ]
  loop
    execute format('alter table public.%I enable row level security', target);
    execute format('revoke all on public.%I from public, anon, authenticated', target);
    execute format('grant select, insert, update, delete on public.%I to authenticated', target);
    execute format('grant all on public.%I to service_role', target);
  end loop;

  -- Tables de preuve : lecture seule pour l'application.
  --
  -- Le REVOKE vise explicitement `authenticated`, et pas seulement `public` et
  -- `anon`. Supabase pose en effet des DEFAULT PRIVILEGES sur le schéma public
  -- qui accordent ALL à `authenticated` sur toute table nouvellement créée :
  -- révoquer de `public` n'enlève donc rien à ce rôle, et un simple GRANT
  -- SELECT ne restreint pas ce qui a déjà été accordé. Sans ce retrait, un
  -- client pourrait tenter un UPDATE sur un instantané ; la RLS le réduirait à
  -- zéro ligne, mais la requête serait ACCEPTÉE au lieu d'être refusée, et la
  -- lecture seule ne serait qu'apparente.
  foreach target in array array['b2_invoice_snapshots', 'invoice_documents']
  loop
    execute format('alter table public.%I enable row level security', target);
    execute format('revoke all on public.%I from public, anon, authenticated', target);
    execute format('grant select on public.%I to authenticated', target);
    execute format('grant all on public.%I to service_role', target);
  end loop;
end
$$;

-- ---------------------------------------------------------------------------
-- Données métier : les quatre commandes, cadrées sur la société.
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array[
    'insureds', 'prescribers', 'drivers', 'vehicles',
    'invoice_transports', 'invoice_lines'
  ]
  loop
    execute format('drop policy if exists %I on public.%I', target || '_select_own', target);
    execute format($p$
      create policy %I on public.%I
        for select to authenticated
        using (company_id = app.current_company_id())
    $p$, target || '_select_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_insert_own', target);
    execute format($p$
      create policy %I on public.%I
        for insert to authenticated
        with check (company_id = app.current_company_id())
    $p$, target || '_insert_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_update_own', target);
    execute format($p$
      create policy %I on public.%I
        for update to authenticated
        using (company_id = app.current_company_id())
        with check (company_id = app.current_company_id())
    $p$, target || '_update_own', target);

    execute format('drop policy if exists %I on public.%I', target || '_delete_own', target);
    execute format($p$
      create policy %I on public.%I
        for delete to authenticated
        using (company_id = app.current_company_id())
    $p$, target || '_delete_own', target);
  end loop;
end
$$;

-- ---------------------------------------------------------------------------
-- company_tariffs — lecture pour tous, écriture réservée aux administrateurs.
-- ---------------------------------------------------------------------------
drop policy if exists company_tariffs_select_own on public.company_tariffs;
create policy company_tariffs_select_own on public.company_tariffs
  for select to authenticated
  using (company_id = app.current_company_id());

drop policy if exists company_tariffs_insert_admin on public.company_tariffs;
create policy company_tariffs_insert_admin on public.company_tariffs
  for insert to authenticated
  with check (company_id = app.current_company_id() and app.is_admin());

drop policy if exists company_tariffs_update_admin on public.company_tariffs;
create policy company_tariffs_update_admin on public.company_tariffs
  for update to authenticated
  using (company_id = app.current_company_id() and app.is_admin())
  with check (company_id = app.current_company_id());

drop policy if exists company_tariffs_delete_admin on public.company_tariffs;
create policy company_tariffs_delete_admin on public.company_tariffs
  for delete to authenticated
  using (company_id = app.current_company_id() and app.is_admin());

-- ---------------------------------------------------------------------------
-- Tables de preuve — lecture seule. L'absence de policy d'écriture est
-- délibérée : elle refuse toute insertion venant de PostgREST, quel que soit le
-- rôle métier de l'appelant.
-- ---------------------------------------------------------------------------
drop policy if exists b2_invoice_snapshots_select_own on public.b2_invoice_snapshots;
create policy b2_invoice_snapshots_select_own on public.b2_invoice_snapshots
  for select to authenticated
  using (company_id = app.current_company_id());

drop policy if exists invoice_documents_select_own on public.invoice_documents;
create policy invoice_documents_select_own on public.invoice_documents
  for select to authenticated
  using (company_id = app.current_company_id());
