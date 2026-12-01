-- =============================================================================
-- 20260831170000_tod_routing
-- La table des organismes destinataires, et l'invariant du centre informatique.
-- Rollback : supabase/rollback/20260831170000_tod_routing.sql
--
-- DEUX RÈGLES D'ACHEMINEMENT, DEUX ENVIRONNEMENTS
--
--   * CNDA_TEST — « Dans le cadre des tests CNDA, le centre informatique doit
--     être valorisé "000" » (consignes du cahier de test). Les codes de
--     régime, caisse et centre sont ceux du mémento, pas ceux de la TOD : le
--     CNDA ne publie pas de TOD pour sa recette.
--   * PRODUCTION — « En production, vous devez utiliser la table des
--     organismes (TOD) présente sur le site du GIE SESAM-Vitale. »
--
-- AUCUNE LOGIQUE DE TOD DANS LE GÉNÉRATEUR B2
--
-- Le générateur n'apprend rien de tout cela. Il lit `origine_fichier` sur la
-- société et le triplet dans `app.invoice_routing()`. Deux mécanismes gardent
-- ces valeurs justes, et aucun ne vit dans le générateur :
--
--   1. Une CONTRAINTE impose « 000 » au centre informatique en mode test. Une
--      contrainte plutôt qu'une fonction : elle ne se contourne pas, pas même
--      par un UPDATE direct, et elle ne demande pas de republier cinq cents
--      lignes de générateur.
--   2. `app.invoice_routing()` consulte la TOD, et elle seule.
--
-- TODO_GIE_VALIDATION — LA TABLE EST VIDE. La TOD est publiée par le GIE
-- SESAM-Vitale et n'a pas été récupérée. Sa STRUCTURE ci-dessous est déduite de
-- son usage — un triplet régime / caisse / centre — et devra être confrontée au
-- fichier officiel. Tant qu'elle est vide, la production retombe sur la chaîne
-- de résolution existante, ce que `tod_routing_readiness()` signale.
-- =============================================================================

create table if not exists public.tod_entries (
  grand_regime text not null check (grand_regime ~ '^[0-9]{2}$'),
  caisse       text not null check (caisse ~ '^[0-9]{3}$'),
  centre       text not null check (centre ~ '^[0-9]{4}$'),
  label        text not null default '',
  -- Toutes les caisses ne reçoivent pas les flux électroniques.
  supports_teletransmission boolean not null default true,
  is_active    boolean not null default true,
  source       text not null default '',
  imported_at  timestamptz not null default now(),
  primary key (grand_regime, caisse)
);

comment on table public.tod_entries is
  'Table des organismes destinataires, publiée par le GIE SESAM-Vitale. VIDE tant qu''elle n''a pas été récupérée : sa structure est déduite de son usage et reste à confronter au fichier officiel.';

create index if not exists tod_entries_active_idx on public.tod_entries (is_active);

alter table public.tod_entries enable row level security;
revoke all on public.tod_entries from public, anon, authenticated;
grant select on public.tod_entries to authenticated;
grant all on public.tod_entries to service_role;

drop policy if exists tod_entries_read on public.tod_entries;
create policy tod_entries_read on public.tod_entries
  for select to authenticated using (true);

-- ---------------------------------------------------------------------------
-- L'INVARIANT DU CENTRE INFORMATIQUE
--
-- En mode test, il vaut « 000 ». La contrainte le rend impossible à violer, y
-- compris par un UPDATE direct — ce qu'aucune fonction de génération ne peut
-- garantir.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'companies_test_centre_informatique') then
    alter table public.companies
      add constraint companies_test_centre_informatique
      check (not b2_test_mode or b2_centre_informatique = '000');
  end if;
end
$$;

comment on constraint companies_test_centre_informatique on public.companies is
  'Consignes du cahier de test : en environnement CNDA, le centre informatique vaut 000. Invariant plutôt que règle de génération : il ne se contourne pas.';

-- ---------------------------------------------------------------------------
-- Le service d'acheminement, qui consulte désormais la TOD en production.
-- ---------------------------------------------------------------------------
create or replace function app.invoice_routing(p_invoice_id uuid)
returns table (
  health_fund_id uuid,
  fund_name      text,
  grand_regime   text,
  caisse         text,
  centre         text,
  supports_teletransmission boolean,
  contract_type  text,
  oc_number      text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ids     uuid[] := app.invoice_transport_ids(p_invoice_id);
  v_fund    public.health_funds;
  v_mutual  public.mutuals;
  v_patient public.patients;
  v_company public.companies;
  v_fund_id uuid;
  v_mut_id  uuid;
  v_pat_id  uuid;
  v_regime  text;
  v_caisse  text;
  v_centre  text;
  v_tod     text;
begin
  if cardinality(v_ids) = 0 then
    return;
  end if;

  -- La prescription retenue est la plus récente rattachée à l'un des trajets,
  -- comme partout ailleurs dans la chaîne. Diverger ici ferait acheminer la
  -- facture vers une caisse que la tarification n'a pas utilisée.
  select pr.health_fund_id, pr.mutual_id, j.patient_id
    into v_fund_id, v_mut_id, v_pat_id
  from public.prescriptions pr
  join public.transport_jobs j on j.id = pr.transport_job_id
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;

  if v_pat_id is null then
    select j.patient_id into v_pat_id
    from public.transport_jobs j where j.id = v_ids[1];
  end if;

  select * into v_patient from public.patients p where p.id = v_pat_id;
  select * into v_company from public.companies c
  where c.id = (select i.company_id from public.invoices i where i.id = p_invoice_id);

  if v_fund_id is not null then
    select * into v_fund from public.health_funds f where f.id = v_fund_id;
  end if;
  if v_mut_id is not null then
    select * into v_mutual from public.mutuals m where m.id = v_mut_id;
  end if;

  -- Le triplet, résolu du plus spécifique au plus général.
  v_regime := coalesce(nullif(v_fund.grand_regime, ''), nullif(v_patient.am_grand_regime, ''),
                       coalesce(v_company.b2_settings ->> 'regime', ''));
  v_caisse := coalesce(nullif(v_fund.caisse, ''), nullif(v_patient.am_caisse, ''),
                       coalesce(v_company.b2_settings ->> 'caisse', ''));
  v_centre := coalesce(nullif(v_fund.centre, ''), nullif(v_patient.am_centre, ''),
                       coalesce(v_company.b2_settings ->> 'centre', ''));

  -- EN PRODUCTION, LA TOD FAIT AUTORITÉ.
  --
  -- « En production, vous devez utiliser la table des organismes (TOD)
  --   présente sur le site du GIE SESAM-Vitale. » Un centre saisi à la main ou
  --   hérité d'une fiche patiente n'engage personne ; la TOD, si.
  --
  -- En mode test, elle est ignorée : le cahier impose ses propres codes, et le
  -- CNDA ne publie pas de TOD pour son environnement de recette.
  if not v_company.b2_test_mode then
    select t.centre into v_tod
    from public.tod_entries t
    where t.grand_regime = v_regime and t.caisse = v_caisse and t.is_active
    limit 1;
    if v_tod is not null then
      v_centre := v_tod;
    end if;
  end if;

  return query select
    v_fund.id,
    coalesce(v_fund.name, ''),
    v_regime, v_caisse, v_centre,
    coalesce(v_fund.supports_teletransmission, true),
    coalesce(v_mutual.contract_type, ''),
    coalesce(v_mutual.oc_number, '');
end
$$;

comment on function app.invoice_routing(uuid) is
  'Acheminement d''une facture : caisse débitrice, triplet régime/caisse/centre et données OC, résolus à une seule place. En production, la TOD fait autorité sur le centre ; en test, les codes du mémento s''appliquent.';

revoke all on function app.invoice_routing(uuid) from public, anon;
grant execute on function app.invoice_routing(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- L'état du routage, pour l'écran de diagnostic.
--
-- Une question, une réponse : « sommes-nous en état d'acheminer en production ? »
-- ---------------------------------------------------------------------------
create or replace function public.tod_routing_readiness()
returns table (
  environnement       text,
  centre_informatique text,
  tod_entries         integer,
  prete               boolean,
  message             text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    case when c.b2_test_mode then 'CNDA_TEST' else 'PRODUCTION' end,
    c.b2_centre_informatique,
    (select count(*)::int from public.tod_entries where is_active),
    c.b2_test_mode or (select count(*) from public.tod_entries where is_active) > 0,
    case
      when c.b2_test_mode then
        'Environnement de test : centre informatique 000, codes du mémento. La TOD n''est pas consultée.'
      when (select count(*) from public.tod_entries where is_active) = 0 then
        'PRODUCTION sans TOD : le centre est résolu par la chaîne de repli. Récupérer la table des organismes sur le site du GIE SESAM-Vitale avant toute mise en service.'
      else
        'Production : le centre est résolu par la TOD.'
    end
  from public.companies c
  where c.id = app.current_company_id();
$$;

comment on function public.tod_routing_readiness() is
  'Sommes-nous en état d''acheminer ? Environnement, centre informatique, nombre d''entrées de TOD actives, et ce qui manque le cas échéant.';

revoke all on function public.tod_routing_readiness() from public, anon;
grant execute on function public.tod_routing_readiness() to authenticated, service_role;
