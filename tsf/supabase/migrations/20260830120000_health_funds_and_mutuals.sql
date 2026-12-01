-- =============================================================================
-- 20260830120000_health_funds_and_mutuals
-- Les caisses et les mutuelles cessent d'être du texte libre.
-- Rollback : supabase/rollback/20260830120000_health_funds_and_mutuals.sql
--
-- POURQUOI
--
-- `prescriptions.fund` et `prescriptions.mutual` sont aujourd'hui des chaînes
-- saisies à la main. Trois conséquences, toutes mesurables :
--
--   1. Le type 2 du flux B2 réclame le grand régime, la caisse gestionnaire et
--      le centre gestionnaire. Ils viennent aujourd'hui de `patients.am_*`,
--      saisis fiche par fiche, sans référentiel qui les valide ni les partage.
--   2. Les zones « type de contrat OC » et « numéro OC » du type 2 ne sont
--      alimentées par rien : aucune donnée de mutuelle n'est structurée.
--   3. La norme impose de scinder les lots par organisme débiteur. On ne
--      regroupe pas sur du texte libre — « CPAM 75 » et « C.P.A.M. de Paris »
--      désignent le même organisme et ne se comparent pas.
--
-- PORTÉE : la SOCIÉTÉ, comme les prescripteurs
--
-- Une caisse est une entité nationale, mais chaque société ne travaille qu'avec
-- les siennes et doit pouvoir en ajouter une sans attendre. C'est exactement le
-- choix déjà fait pour `prescribers` et `vehicles`, et il évite d'ouvrir un
-- canal d'administration pour une donnée que l'utilisateur connaît mieux que
-- nous.
--
-- CE QUE CETTE MIGRATION NE FAIT PAS
--
-- Elle ne supprime ni `prescriptions.fund` ni `prescriptions.mutual`. Les
-- factures déjà validées portent ces libellés dans leur instantané, et une
-- migration additive ne retire pas une colonne dont un document opposable
-- dépend. Les deux colonnes deviennent une copie d'affichage ; la clé métier
-- est désormais l'identifiant du référentiel.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Caisses d'assurance maladie obligatoire.
-- ---------------------------------------------------------------------------
create table if not exists public.health_funds (
  id            uuid primary key default gen_random_uuid(),
  -- Le `company_id` est DÉFAULTÉ depuis la session, et non envoyé par le
  -- client comme sur les tables plus anciennes.
  --
  -- La RLS vérifie ce champ, elle ne le remplit pas : une insertion qui
  -- l'omettait était refusée en 42501, message qui parle de privilèges et
  -- n'aide personne. Avec ce défaut, le client ne peut plus exprimer une
  -- valeur fausse — il n'y a plus rien à falsifier, et la policy reste le
  -- garde-fou si quelqu'un en fournit une quand même.
  company_id    uuid not null default app.current_company_id()
                     references public.companies (id) on delete cascade,
  name          text not null,
  -- Le triplet d'acheminement du type 2. Les longueurs sont celles du plan des
  -- enregistrements, pas une convention locale : les y contrôler évite un
  -- fichier rejeté en bloc pour un code à deux chiffres au lieu de trois.
  grand_regime  text not null default '' check (grand_regime = '' or grand_regime ~ '^[0-9]{2}$'),
  caisse        text not null default '' check (caisse = '' or caisse ~ '^[0-9]{3}$'),
  centre        text not null default '' check (centre = '' or centre ~ '^[0-9]{4}$'),
  department    text not null default '' check (department = '' or department ~ '^([0-9]{2}|2[AB])$'),
  -- Toutes les caisses ne reçoivent pas les flux électroniques. Le dire ici
  -- évite de préparer un lot qui n'a nulle part où aller.
  supports_teletransmission boolean not null default true,
  is_active     boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, company_id),
  constraint health_funds_name_not_blank check (btrim(name) <> '')
);

-- Un même organisme ne s'enregistre pas deux fois dans une société : c'est ce
-- qui garantit qu'un regroupement de lot par caisse est sans ambiguïté.
create unique index if not exists health_funds_company_codes_key
  on public.health_funds (company_id, grand_regime, caisse, centre)
  where grand_regime <> '' and caisse <> '';

comment on table public.health_funds is
  'Caisses d''AMO d''une société : acheminement du type 2 et éligibilité à la télétransmission.';

-- ---------------------------------------------------------------------------
-- Organismes complémentaires.
-- ---------------------------------------------------------------------------
create table if not exists public.mutuals (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null default app.current_company_id()
                     references public.companies (id) on delete cascade,
  name          text not null,
  -- Zones 117-118 et 119-128 du type 2, aujourd'hui laissées à blanc faute de
  -- donnée structurée.
  contract_type text not null default '' check (contract_type = '' or contract_type ~ '^[0-9]{2}$'),
  oc_number     text not null default '' check (oc_number = '' or oc_number ~ '^[0-9A-Z]{1,10}$'),
  is_active     boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, company_id),
  constraint mutuals_name_not_blank check (btrim(name) <> '')
);

create unique index if not exists mutuals_company_oc_key
  on public.mutuals (company_id, oc_number)
  where oc_number <> '';

comment on table public.mutuals is
  'Organismes complémentaires d''une société : numéro OC et type de contrat portés par le type 2.';

-- ---------------------------------------------------------------------------
-- Rattachement des prescriptions.
--
-- Clés étrangères COMPOSITES, comme partout ailleurs dans ce schéma : elles
-- interdisent qu'une prescription pointe vers la caisse d'une autre société,
-- ce qu'une clé sur le seul identifiant laisserait passer.
-- ---------------------------------------------------------------------------
alter table public.prescriptions
  add column if not exists health_fund_id uuid,
  add column if not exists mutual_id      uuid;

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'prescriptions_health_fund_fk'
  ) then
    alter table public.prescriptions
      add constraint prescriptions_health_fund_fk
      foreign key (health_fund_id, company_id)
      references public.health_funds (id, company_id) on delete restrict;
  end if;

  if not exists (
    select 1 from pg_constraint where conname = 'prescriptions_mutual_fk'
  ) then
    alter table public.prescriptions
      add constraint prescriptions_mutual_fk
      foreign key (mutual_id, company_id)
      references public.mutuals (id, company_id) on delete restrict;
  end if;
end
$$;

comment on column public.prescriptions.health_fund_id is
  'Caisse débitrice. C''est elle qui décide du lot de télétransmission, jamais le libellé `fund`.';

-- ---------------------------------------------------------------------------
-- Horodatage, comme les autres tables métier.
-- ---------------------------------------------------------------------------
drop trigger if exists health_funds_touch on public.health_funds;
create trigger health_funds_touch
  before update on public.health_funds
  for each row execute function app.touch_updated_at();

drop trigger if exists mutuals_touch on public.mutuals;
create trigger mutuals_touch
  before update on public.mutuals
  for each row execute function app.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Privilèges et RLS : le motif exact des autres référentiels de société.
-- ---------------------------------------------------------------------------
do $$
declare
  target text;
begin
  foreach target in array array['health_funds', 'mutuals']
  loop
    execute format('alter table public.%I enable row level security', target);
    -- Le retrait vise explicitement `authenticated` : les DEFAULT PRIVILEGES
    -- de Supabase lui accordent ALL sur toute table nouvellement créée dans
    -- `public`, et révoquer de `public` seul n'enlèverait rien.
    execute format('revoke all on public.%I from public, anon, authenticated', target);
    execute format('grant select, insert, update, delete on public.%I to authenticated', target);
    execute format('grant all on public.%I to service_role', target);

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
-- L'acheminement d'une facture, résolu à une seule place.
--
-- Trois sources possibles, dans cet ordre : la caisse de la prescription, puis
-- les codes portés par le bénéficiaire, puis les réglages de la société. La
-- dernière n'est qu'un filet de sécurité pour les fiches antérieures au
-- référentiel — elle ne doit pas devenir la norme, car le régime et la caisse
-- décrivent les droits de l'ASSURÉ, pas l'activité du transporteur.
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

  return query select
    v_fund.id,
    coalesce(v_fund.name, ''),
    coalesce(nullif(v_fund.grand_regime, ''), nullif(v_patient.am_grand_regime, ''),
             coalesce(v_company.b2_settings ->> 'regime', '')),
    coalesce(nullif(v_fund.caisse, ''), nullif(v_patient.am_caisse, ''),
             coalesce(v_company.b2_settings ->> 'caisse', '')),
    coalesce(nullif(v_fund.centre, ''), nullif(v_patient.am_centre, ''),
             coalesce(v_company.b2_settings ->> 'centre', '')),
    coalesce(v_fund.supports_teletransmission, true),
    coalesce(v_mutual.contract_type, ''),
    coalesce(v_mutual.oc_number, '');
end
$$;

comment on function app.invoice_routing(uuid) is
  'Acheminement d''une facture : caisse débitrice, triplet régime/caisse/centre et données OC, résolus à une seule place.';
