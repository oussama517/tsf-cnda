-- =============================================================================
-- 20260903170000_production_lot_grouping
-- Un fichier peut porter plusieurs lots, sans que le parcours CNDA change.
-- Rollback : supabase/rollback/20260903170000_production_lot_grouping.sql
--
-- CE QUE LE DOCUMENT DEMANDE
--
-- ETS-DT-003 v02.20 § 3.2 (ML31) : « Chaque fichier est borné par un
-- enregistrement "Type 000" (début) puis "Type 999" (fin) et regroupe de 1 à n
-- lots avec une capacité théorique de 999 lots par fichier. Les lots sont
-- regroupés en fichier selon les critères suivants : Numéro d'émetteur ; Type
-- de destinataire ; Numéro de destinataire ; Zone de certification du lot. »
--
-- Et, explicitement pour nous : « pour les transporteurs et les "Autres PS" :
-- un fichier regroupe des lots relatifs à un même numéro de destinataire ».
--
-- CE QUI NE CHANGE PAS
--
-- Le parcours de recette. Le cahier CNDA impose un cas, un lot, un fichier, et
-- c'est ce que `build_b2_file()` fait depuis toujours. `build_b2_file_grouped()`
-- REFUSE de grouper en mode test : la recette doit rester simple et
-- déterministe, et un fichier à deux lots n'y aurait aucun sens.
--
-- COMMENT LE FICHIER GROUPÉ EST CONSTRUIT
--
-- Sans refondre le sérialiseur. `b2_flow()` produit déjà, pour un lot, la
-- séquence 000 · 1 · factures · 6 · 999. Un fichier à plusieurs lots est donc
-- le 000 du premier, suivi des blocs 1..6 de chacun, suivi d'un 999 dont le
-- volume et le nombre de lots sont recalculés.
--
-- Réutiliser le générateur plutôt que le dupliquer garantit qu'un lot écrit de
-- la même façon, qu'il parte seul ou accompagné. Une seconde implémentation
-- finirait par diverger, et c'est celle qu'on éprouve le moins qui partirait.
--
-- L'IDENTIFICATION DU FICHIER
--
-- ETS-DT-003 [00050] : elle « doit impérativement différer d'un fichier à
-- l'autre ». Pour un fichier groupé, c'est celle du PREMIER lot qu'il porte.
-- Comme un lot n'appartient qu'à un seul fichier — `transmission_file_batches`
-- l'impose — deux fichiers ne peuvent pas partager la même.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- La clé de regroupement d'un lot.
--
-- Les quatre critères du § 3.2, calculés PAR LOT et non par société : le
-- destinataire dépend de la caisse des bénéficiaires, que `app.invoice_routing`
-- résout facture par facture. En mode test cette résolution retombe sur le
-- référentiel de la société, de sorte que la clé y est constante — ce qui est
-- exactement ce qu'on veut pour la recette.
--
-- Un lot dont les factures n'iraient pas toutes au même organisme n'est pas
-- groupable : il n'est même pas correct, un lot s'adressant à un destinataire
-- et un seul. La fonction le dit plutôt que de choisir pour vous.
-- ---------------------------------------------------------------------------
create or replace function app.batch_grouping_key(p_batch_id uuid)
returns table (
  emitter            text,
  recipient_type     text,
  recipient_number   text,
  certification_zone text,
  groupable          boolean,
  reason             text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company public.companies;
  v_batch   public.transmission_batches;
  v_regimes text[];
  v_caisses text[];
  v_nb      integer;
begin
  select b.* into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = app.current_company_id();
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;
  select c.* into v_company from public.companies c where c.id = v_batch.company_id;

  select count(*) into v_nb
  from public.transmission_batch_invoices bi where bi.batch_id = p_batch_id;

  if v_nb = 0 then
    return query select
      '', '', '', '', false,
      'Le lot ne porte aucune facture : il n''a pas de destinataire, et rien à regrouper.';
    return;
  end if;

  select array_agg(distinct r.grand_regime), array_agg(distinct r.caisse)
    into v_regimes, v_caisses
  from public.transmission_batch_invoices bi
  cross join lateral app.invoice_routing(bi.invoice_id) r
  where bi.batch_id = p_batch_id;

  if cardinality(v_regimes) > 1 or cardinality(v_caisses) > 1 then
    return query select
      '', '', '', '', false,
      format('Les factures de ce lot ne vont pas toutes au même organisme : régimes %s, caisses %s. Un lot s''adresse à un destinataire et un seul.',
             array_to_string(v_regimes, ', '), array_to_string(v_caisses, ', '));
    return;
  end if;

  return query select
    coalesce(nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''),
             coalesce(v_company.am_number, '')),
    coalesce(v_company.b2_recipient_type, ''),
    app.b2_recipient_number(v_regimes[1], v_company.b2_centre_informatique, v_caisses[1]),
    -- ETS-DT-003 [0697] : zone facultative, et la signature des lots (§ 3.1.2)
    -- n'est pas implémentée. Tant qu'aucun lot n'est signé, tous partagent la
    -- même zone — vide — et ce critère ne sépare rien.
    '',
    true,
    format('Destinataire %s, émetteur %s.',
           app.b2_recipient_number(v_regimes[1], v_company.b2_centre_informatique, v_caisses[1]),
           coalesce(nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''),
                    coalesce(v_company.am_number, '')));
end
$$;

comment on function app.batch_grouping_key(uuid) is
  'Les quatre critères de regroupement d''ETS-DT-003 § 3.2, calculés par lot. Un lot dont les factures visent plusieurs organismes n''est pas groupable, et la raison le dit.';

-- ---------------------------------------------------------------------------
-- Quels lots un fichier porte.
--
-- `transmission_files.batch_id` désigne désormais le lot d'ANCRAGE — le premier
-- du fichier, celui dont l'identification sert au type 000. Cette table dit les
-- autres, et impose l'invariant qui compte : un lot n'appartient qu'à un seul
-- fichier.
-- ---------------------------------------------------------------------------
create table if not exists public.transmission_file_batches (
  file_id    uuid not null references public.transmission_files (id) on delete restrict,
  batch_id   uuid not null,
  company_id uuid not null references public.companies (id) on delete restrict,
  lot_rank   integer not null check (lot_rank between 1 and 999),
  created_at timestamptz not null default now(),
  primary key (file_id, batch_id),
  -- Un lot ne part qu'une fois, dans un fichier et un seul.
  unique (batch_id),
  unique (file_id, lot_rank),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete restrict
);

alter table public.transmission_file_batches enable row level security;
revoke all on public.transmission_file_batches from public, anon, authenticated;
grant select on public.transmission_file_batches to authenticated;
grant all on public.transmission_file_batches to service_role;

drop policy if exists transmission_file_batches_select_own on public.transmission_file_batches;
create policy transmission_file_batches_select_own on public.transmission_file_batches
  for select to authenticated using (company_id = app.current_company_id());

comment on table public.transmission_file_batches is
  'Les lots que porte un fichier, dans l''ordre. Un lot n''appartient qu''à un seul fichier — c''est l''invariant que cette table existe pour tenir.';

-- Le lien vaut pour les fichiers déjà produits : ils portent un lot, le leur.
insert into public.transmission_file_batches (file_id, batch_id, company_id, lot_rank)
select f.id, f.batch_id, f.company_id, 1
from public.transmission_files f
on conflict (batch_id) do nothing;

-- Un lien est un fait, comme le fichier qu'il décrit.
create or replace function app.forbid_file_batch_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'the batches carried by a transmitted file cannot be changed'
    using errcode = '23514', hint = 'file_batches_frozen';
end
$$;

drop trigger if exists transmission_file_batches_frozen on public.transmission_file_batches;
create trigger transmission_file_batches_frozen
  before update or delete on public.transmission_file_batches
  for each row execute function app.forbid_file_batch_mutation();

-- ---------------------------------------------------------------------------
-- Quels lots peuvent voyager ensemble.
--
-- La fonction ne groupe rien : elle montre. C'est l'écran qu'on regarde avant
-- de décider, et le moyen de constater qu'un lot est resté seul parce que son
-- destinataire diffère, et non parce qu'on l'a oublié.
-- ---------------------------------------------------------------------------
create or replace function public.groupable_batches()
returns table (
  batch_id         uuid,
  batch_number     text,
  invoice_count    integer,
  recipient_number text,
  groupable        boolean,
  already_in_file  boolean,
  reason           text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select b.id,
         b.number,
         (select count(*)::integer from public.transmission_batch_invoices bi
          where bi.batch_id = b.id),
         k.recipient_number,
         k.groupable and not exists (
           select 1 from public.transmission_file_batches fb where fb.batch_id = b.id),
         exists (select 1 from public.transmission_file_batches fb where fb.batch_id = b.id),
         case
           when exists (select 1 from public.transmission_file_batches fb where fb.batch_id = b.id)
             then 'Ce lot est déjà porté par un fichier.'
           else k.reason
         end
  from public.transmission_batches b
  cross join lateral app.batch_grouping_key(b.id) k
  where b.company_id = app.current_company_id()
    and b.status = 'prepare'
  order by b.number;
$$;

comment on function public.groupable_batches() is
  'Les lots préparés, avec leur destinataire et le motif qui les rend groupables ou non. Ne groupe rien : montre.';

revoke all on function public.groupable_batches() from public, anon;
grant execute on function public.groupable_batches() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Les enregistrements d'un fichier à plusieurs lots.
--
-- Le 000 du premier lot, les blocs 1..6 de chacun, un 999 recalculé. Le
-- générateur n'est pas dupliqué : il est appelé lot par lot.
-- ---------------------------------------------------------------------------
create or replace function public.b2_flow_grouped(p_batch_ids uuid[])
returns table (line_number integer, record_type text, content text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ids   uuid[];
  v_first uuid;
  v_id    uuid;
  v_n     integer := 0;
  v_rec   text;
  v_999   text;
  v_key   record;
  v_ref   record;
begin
  if p_batch_ids is null or cardinality(p_batch_ids) = 0 then
    raise exception 'no batch to group'
      using errcode = '22023', hint = 'no_batch_to_group';
  end if;

  -- ETS-DT-003 § 3.2 : « une capacité théorique de 999 lots par fichier ».
  if cardinality(p_batch_ids) > 999 then
    raise exception 'a file cannot carry more than 999 lots'
      using errcode = '23514', hint = 'file_lot_ceiling';
  end if;

  -- L'ordre du fichier est celui des numéros de lot : « Les lots peuvent être
  -- triés par ordre croissant de numéro de lot » (§ 3.2).
  select array_agg(b.id order by b.number)
    into v_ids
  from public.transmission_batches b
  where b.id = any (p_batch_ids) and b.company_id = app.current_company_id();

  if cardinality(v_ids) is distinct from cardinality(p_batch_ids) then
    raise exception 'some batches do not belong to this company'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  -- Les quatre critères doivent concorder. On les compare au premier lot.
  select * into v_ref from app.batch_grouping_key(v_ids[1]);
  if not v_ref.groupable then
    raise exception 'batch % cannot be grouped: %', v_ids[1], v_ref.reason
      using errcode = '23514', hint = 'batch_not_groupable';
  end if;

  foreach v_id in array v_ids loop
    select * into v_key from app.batch_grouping_key(v_id);
    if not v_key.groupable then
      raise exception 'batch % cannot be grouped: %', v_id, v_key.reason
        using errcode = '23514', hint = 'batch_not_groupable';
    end if;
    if (v_key.emitter, v_key.recipient_type, v_key.recipient_number, v_key.certification_zone)
       is distinct from
       (v_ref.emitter, v_ref.recipient_type, v_ref.recipient_number, v_ref.certification_zone)
    then
      raise exception 'batches do not share the same grouping key: % vs %',
        v_ref.recipient_number, v_key.recipient_number
        using errcode = '23514', hint = 'grouping_key_mismatch';
    end if;
  end loop;

  v_first := v_ids[1];

  -- === L'en-tête, celui du premier lot ====================================
  select f.content into v_rec
  from public.b2_flow(v_first) f where f.record_type = '000';
  v_n := v_n + 1;
  line_number := v_n; record_type := '000'; content := v_rec;
  return next;

  -- === Les blocs de lots, dans l'ordre ====================================
  foreach v_id in array v_ids loop
    for v_rec, record_type in
      select f.content, f.record_type
      from public.b2_flow(v_id) f
      where f.record_type not in ('000', '999')
      order by f.line_number
    loop
      v_n := v_n + 1;
      line_number := v_n; content := v_rec;
      return next;
    end loop;
  end loop;

  -- === Le pied, recalculé =================================================
  select f.content into v_999
  from public.b2_flow(v_first) f where f.record_type = '999';

  -- Le volume compte le 999 lui-même : c'est le nombre d'enregistrements que
  -- le destinataire doit avoir lus quand il atteint cette ligne.
  v_999 := app.b2_set(v_999, '999', 'volume_fichier', (v_n + 1)::text);
  v_999 := app.b2_set(v_999, '999', 'nombre_lots', cardinality(v_ids)::text);

  v_n := v_n + 1;
  line_number := v_n; record_type := '999'; content := v_999;
  return next;
end
$$;

comment on function public.b2_flow_grouped(uuid[]) is
  'Enregistrements d''un fichier portant plusieurs lots, ETS-DT-003 § 3.2. Compose les blocs produits par b2_flow() plutôt que de dupliquer le générateur : un lot s''écrit de la même façon, seul ou accompagné.';

revoke all on function public.b2_flow_grouped(uuid[]) from public, anon;
grant execute on function public.b2_flow_grouped(uuid[]) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Les enregistrements du fichier auquel un lot appartient.
--
-- Point d'entrée unique pour tout ce qui doit relire un fichier — le contrôle
-- avant envoi au premier chef. Un lot seul rend son propre flux ; un lot ancré
-- dans un fichier groupé rend celui du fichier entier.
-- ---------------------------------------------------------------------------
create or replace function public.b2_flow_for_file(p_batch_id uuid)
returns table (line_number integer, record_type text, content text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_file uuid;
  v_ids  uuid[];
begin
  select fb.file_id into v_file
  from public.transmission_file_batches fb
  where fb.batch_id = p_batch_id and fb.company_id = app.current_company_id();

  if v_file is null then
    return query select f.line_number, f.record_type, f.content
                 from public.b2_flow(p_batch_id) f;
    return;
  end if;

  select array_agg(fb.batch_id order by fb.lot_rank) into v_ids
  from public.transmission_file_batches fb
  where fb.file_id = v_file;

  if cardinality(v_ids) = 1 then
    return query select f.line_number, f.record_type, f.content
                 from public.b2_flow(v_ids[1]) f;
  else
    return query select f.line_number, f.record_type, f.content
                 from public.b2_flow_grouped(v_ids) f;
  end if;
end
$$;

comment on function public.b2_flow_for_file(uuid) is
  'Enregistrements du fichier auquel ce lot appartient, groupé ou non. Point d''entrée unique pour relire un fichier : le contrôle avant envoi s''y adresse, et n''a donc pas à savoir si le fichier porte un lot ou dix.';

revoke all on function public.b2_flow_for_file(uuid) from public, anon;
grant execute on function public.b2_flow_for_file(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Produire un fichier groupé.
--
-- Le refus en mode test n'est pas une précaution excessive : le cahier CNDA
-- impose un cas, un lot, un fichier, et la recette doit rester déterministe.
-- Grouper y produirait un fichier que le plan de tests ne sait pas décrire.
-- ---------------------------------------------------------------------------
create or replace function public.build_b2_file_grouped(p_batch_ids uuid[])
returns public.transmission_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_comp    public.companies;
  v_ids     uuid[];
  v_id      uuid;
  v_anchor  public.transmission_batches;
  v_row     public.transmission_files;
  v_content text;
  v_count   integer;
  v_total   bigint;
  v_rank    integer := 0;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;
  if p_batch_ids is null or cardinality(p_batch_ids) = 0 then
    raise exception 'no batch to group'
      using errcode = '22023', hint = 'no_batch_to_group';
  end if;

  select c.* into v_comp from public.companies c where c.id = v_company;

  -- LA RECETTE NE GROUPE PAS.
  --
  -- Un cas, un lot, un fichier : c'est la règle du cahier CNDA, plus précise
  -- que le § 3.2 sur ce point, et c'est elle qui prime. `build_b2_file()` reste
  -- le chemin de la recette.
  if v_comp.b2_test_mode and cardinality(p_batch_ids) > 1 then
    raise exception 'the CNDA test path keeps one lot per file'
      using errcode = '23514', hint = 'no_grouping_in_test_mode';
  end if;

  select array_agg(b.id order by b.number) into v_ids
  from public.transmission_batches b
  where b.id = any (p_batch_ids) and b.company_id = v_company;

  if cardinality(v_ids) is distinct from cardinality(p_batch_ids) then
    raise exception 'some batches do not belong to this company'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  -- Un lot déjà porté par un fichier ne repart pas dans un second.
  foreach v_id in array v_ids loop
    if exists (select 1 from public.transmission_file_batches fb where fb.batch_id = v_id) then
      raise exception 'batch % is already carried by a file', v_id
        using errcode = '23505', hint = 'batch_already_in_file';
    end if;
  end loop;

  if coalesce(btrim(v_comp.am_number), '') = '' then
    raise exception 'the company has no AM number'
      using errcode = '22023', hint = 'missing_am_number';
  end if;
  if not v_comp.b2_test_mode and v_comp.b2_agreement_number = 'TESTCNDA0100' then
    raise exception 'the generic CNDA test number cannot be used in production'
      using errcode = '23514', hint = 'test_number_in_production';
  end if;

  select b.* into v_anchor from public.transmission_batches b where b.id = v_ids[1];

  -- La composition et les contrôles de clé vivent dans b2_flow_grouped().
  select string_agg(f.content, E'\n' order by f.line_number), count(*)
    into v_content, v_count
  from public.b2_flow_grouped(v_ids) f;

  if v_content is null then
    raise exception 'the batches produced no record'
      using errcode = '22023', hint = 'empty_flow';
  end if;

  select coalesce(sum(l.base_cents), 0) into v_total
  from public.invoice_lines l
  join public.transmission_batch_invoices bi on bi.invoice_id = l.invoice_id
  where bi.batch_id = any (v_ids);

  insert into public.transmission_files
    (batch_id, company_id, filename, content, sha256, record_count, total_cents, is_test)
  values (
    v_ids[1], v_company,
    btrim(v_comp.am_number) || '_' || v_anchor.number
      || case when cardinality(v_ids) > 1
              then '_' || cardinality(v_ids)::text || 'lots' else '' end || '.b2',
    v_content,
    encode(extensions.digest(v_content, 'sha256'), 'hex'),
    v_count, v_total, v_comp.b2_test_mode
  )
  returning * into v_row;

  foreach v_id in array v_ids loop
    v_rank := v_rank + 1;
    insert into public.transmission_file_batches (file_id, batch_id, company_id, lot_rank)
    values (v_row.id, v_id, v_company, v_rank);
  end loop;

  return v_row;
end
$$;

comment on function public.build_b2_file_grouped(uuid[]) is
  'Produit un fichier portant plusieurs lots, ETS-DT-003 § 3.2. Refuse en mode test : le cahier CNDA impose un cas, un lot, un fichier, et la recette doit rester déterministe.';

revoke all on function public.build_b2_file_grouped(uuid[]) from public, anon;
grant execute on function public.build_b2_file_grouped(uuid[]) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le chemin d'un seul lot rejoint la même table.
--
-- Rien ne doit connaître deux chemins : un fichier à un lot se déclare comme un
-- fichier groupé, avec un seul lien. C'est ce qui permet au contrôle avant
-- envoi de ne pas savoir s'il relit un lot ou dix.
-- ---------------------------------------------------------------------------
create or replace function public.build_b2_file(p_batch_id uuid)
returns public.transmission_files
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_batch   public.transmission_batches;
  v_comp    public.companies;
  v_row     public.transmission_files;
  v_content text;
  v_count   integer;
  v_total   bigint;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  -- Le lot est-il DÉJÀ porté par un fichier ? Il peut l'être sans en être
  -- l'ancre : dans un fichier groupé, un seul lot donne son identification au
  -- type 000, les autres y figurent sans que `transmission_files.batch_id` les
  -- désigne. Chercher par la seule ancre reviendrait à produire un second
  -- fichier pour un lot déjà parti.
  select f.* into v_row
  from public.transmission_files f
  join public.transmission_file_batches fb on fb.file_id = f.id
  where fb.batch_id = p_batch_id and fb.company_id = v_company;
  if found then
    return v_row;
  end if;

  select * into v_row from public.transmission_files f where f.batch_id = p_batch_id;
  if found then
    return v_row;
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  if coalesce(btrim(v_comp.am_number), '') = '' then
    raise exception 'the company has no AM number'
      using errcode = '22023', hint = 'missing_am_number';
  end if;
  -- Le numéro générique de test ne doit jamais partir en production, et le
  -- volet technique du CNDA l'écrit en toutes lettres.
  if not v_comp.b2_test_mode and v_comp.b2_agreement_number = 'TESTCNDA0100' then
    raise exception 'the generic CNDA test number cannot be used in production'
      using errcode = '23514', hint = 'test_number_in_production';
  end if;

  select string_agg(f.content, E'\n' order by f.line_number), count(*)
    into v_content, v_count
  from public.b2_flow(p_batch_id) f;

  if v_content is null then
    raise exception 'the batch produced no record'
      using errcode = '22023', hint = 'empty_flow';
  end if;

  select coalesce(sum(l.base_cents), 0) into v_total
  from public.invoice_lines l
  join public.transmission_batch_invoices bi on bi.invoice_id = l.invoice_id
  where bi.batch_id = p_batch_id;

  insert into public.transmission_files
    (batch_id, company_id, filename, content, sha256, record_count, total_cents, is_test)
  values (
    p_batch_id, v_company,
    btrim(v_comp.am_number) || '_' || v_batch.number || '.b2',
    v_content,
    encode(extensions.digest(v_content, 'sha256'), 'hex'),
    v_count, v_total, v_comp.b2_test_mode
  )
  returning * into v_row;

  -- Un fichier à un lot est un fichier comme un autre : il se déclare dans la
  -- même table que les fichiers groupés, pour que rien n'ait à connaître deux
  -- chemins.
  insert into public.transmission_file_batches (file_id, batch_id, company_id, lot_rank)
  values (v_row.id, p_batch_id, v_company, 1);

  return v_row;
end
$$;

-- ---------------------------------------------------------------------------
-- Le contrôle avant envoi relit LE FICHIER, et non le lot.
--
-- Il prenait ses types dans `b2_flow(p_batch_id)`, ce qui ne décrivait que le
-- lot. Sur un fichier groupé, la comparaison aurait annoncé un décalage
-- d'enregistrements qui n'existait pas.
-- ---------------------------------------------------------------------------
create or replace function public.b2_file_preflight(p_batch_id uuid)
returns table (
  code     text,
  severity text,
  message  text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company uuid := app.current_company_id();
  v_comp    public.companies;
  v_batch   public.transmission_batches;
  v_file    public.transmission_files;
  v_lines   text[];
  v_types   text[];
  v_n       integer;
  v_head    text;
  v_foot    text;
  v_end     text;
  v_nb_t2   integer;
  v_nb_t5   integer;
  v_nb_actes integer;
  v_sum_t5  bigint;
  v_declared bigint;
  v_gaps    integer;
  v_lot     text;
  -- Compteurs PAR LOT. Les compteurs de fichier ci-dessus servent aux
  -- contrôles qui portent sur le fichier entier ; ceux-ci se remettent à zéro
  -- à chaque type 1, parce qu'un pied de lot ne déclare que SON lot.
  v_lot_t2    integer := 0;
  v_lot_t5    integer := 0;
  v_lot_actes integer := 0;
  v_lot_sum   bigint  := 0;
  v_nb_lots   integer := 0;
  i         integer;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_batch from public.transmission_batches b
  where b.id = p_batch_id and b.company_id = v_company;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  -- Le fichier de ce lot, qu'il en soit l'ancre ou l'un des lots portés.
  select f.* into v_file
  from public.transmission_files f
  join public.transmission_file_batches fb on fb.file_id = f.id
  where fb.batch_id = p_batch_id and fb.company_id = v_company;
  if not found then
    select * into v_file from public.transmission_files f where f.batch_id = p_batch_id;
  end if;
  if v_file.id is null then
    return query select 'file.missing', 'error',
      'Aucun fichier B2 n''a été produit pour ce lot : il n''y a rien à contrôler.';
    return;
  end if;

  v_lines := string_to_array(v_file.content, E'\n');
  v_n := cardinality(v_lines);

  -- LE TYPE NE SE DEVINE PAS DEPUIS LE CONTENU.
  --
  -- `app.b2_blank()` écrit le type cadré à gauche sur trois caractères, mais la
  -- première zone de la plupart des types commence en position 2 et le
  -- recouvre : « 1 » suivi du numéro de PS ne se distingue pas de « 199 » à la
  -- lecture. Seul le générateur sait de quel type est chaque ligne, et il le
  -- déclare. On le lui demande.
  select array_agg(f.record_type order by f.line_number)
    into v_types
  from public.b2_flow_for_file(p_batch_id) f;

  if cardinality(v_types) is distinct from v_n then
    return query select 'file.out_of_sync', 'error',
      format('Le fichier conservé compte %s enregistrement(s) et le lot en produirait %s : régénérez le lot avant de transmettre.',
             v_n, coalesce(cardinality(v_types), 0));
    return;
  end if;

  -- === Structure ===========================================================
  --
  -- La largeur d'abord : un enregistrement qui ne fait pas 128 caractères
  -- décale toutes les zones qui suivent, et le fichier est rejeté en bloc sans
  -- que le message de service dise laquelle.
  for i in 1 .. v_n loop
    if length(v_lines[i]) <> 128 then
      return query select 'file.record_width', 'error',
        format('Enregistrement n° %s : %s caractères au lieu de 128.',
               i, length(v_lines[i]));
    end if;
  end loop;

  v_head := v_types[1];
  v_end  := v_types[v_n];
  v_foot := case when v_n >= 2 then v_types[v_n - 1] end;

  -- L'ordre de l'Annexe 29 : 000 → 1 → [factures] → 6 → 999.
  if v_head <> '000' then
    return query select 'file.header_missing', 'error',
      format('Le fichier doit commencer par un enregistrement 000, il commence par « %s ».', v_head);
  end if;
  if v_end <> '999' then
    return query select 'file.footer_missing', 'error',
      format('Le fichier doit finir par un enregistrement 999, il finit par « %s ».', v_end);
  end if;
  if v_n >= 2 and v_types[2] <> '1' then
    return query select 'file.batch_header_missing', 'error',
      'L''en-tête de lot (type 1) doit suivre immédiatement l''en-tête de fichier.';
  end if;
  if v_foot is distinct from '6' then
    return query select 'file.batch_footer_missing', 'error',
      'Le pied de lot (type 6) doit précéder immédiatement la fin de fichier.';
  end if;

  v_nb_t2 := (select count(*) from unnest(v_types) t where t = '2');
  v_nb_t5 := (select count(*) from unnest(v_types) t where t = '5');
  v_nb_actes := (select count(*) from unnest(v_types) t where t in ('4', '4A', '4T', '4U'));

  if v_nb_t2 = 0 then
    return query select 'file.no_invoice', 'error',
      'Le fichier ne contient aucune facture : un lot vide n''a rien à transmettre.';
  end if;
  if v_nb_t2 <> v_nb_t5 then
    return query select 'file.invoice_totals_mismatch', 'error',
      format('%s facture(s) déclarée(s) en type 2 pour %s total(aux) de type 5 : chaque facture doit porter le sien.',
             v_nb_t2, v_nb_t5);
  end if;

  -- === Cohérence déclarée du pied de lot ===================================
  --
  -- C'est le premier contrôle du serveur Frontal, et le plus impitoyable : un
  -- écart d'un centime entre le type 6 et la somme des types 5 fait rejeter le
  -- lot entier.
  for i in 1 .. v_n loop
    -- UN PIED DE LOT NE DÉCLARE QUE SON LOT.
    --
    -- Les compteurs se remettent à zéro à chaque en-tête. Tant qu'un fichier ne
    -- portait qu'un lot, compter sur le fichier entier revenait au même ; sur un
    -- fichier groupé, chaque pied aurait été comparé à la somme de tous.
    if v_types[i] = '1' then
      v_nb_lots   := v_nb_lots + 1;
      v_lot_t2    := 0;
      v_lot_t5    := 0;
      v_lot_actes := 0;
      v_lot_sum   := 0;
    elsif v_types[i] = '2' then
      v_lot_t2 := v_lot_t2 + 1;
    elsif v_types[i] = '5' then
      v_lot_t5  := v_lot_t5 + 1;
      v_lot_sum := v_lot_sum
                 + coalesce(nullif(app.b2_get(v_lines[i], '5', 'total_facture'), '')::bigint, 0);
    elsif v_types[i] in ('4', '4A', '4T', '4U') then
      v_lot_actes := v_lot_actes + 1;
    end if;

    if v_types[i] = '6' then
      v_declared := nullif(app.b2_get(v_lines[i], '6', 'nombre_factures'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_t2 then
        return query select 'file.declared_invoice_count', 'error',
          format('Le pied du lot %s déclare %s facture(s), le lot en contient %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_t2);
      end if;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'total_type_5'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_t5 then
        return query select 'file.declared_type5_count', 'error',
          format('Le pied du lot %s déclare %s total(aux) de type 5, le lot en contient %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_t5);
      end if;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'nombre_lignes_actes'), '')::bigint;
      if coalesce(v_declared, -1) <> v_lot_actes then
        return query select 'file.declared_act_count', 'error',
          format('Le pied du lot %s déclare %s ligne(s) d''actes, le lot en contient %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_lot_actes);
      end if;

      v_sum_t5 := v_lot_sum;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'montant_facture'), '')::bigint;
      if coalesce(v_declared, -1) <> v_sum_t5 then
        return query select 'file.declared_amount', 'error',
          format('Le pied du lot %s déclare %s centimes, la somme de ses factures vaut %s.',
                 v_nb_lots, coalesce(v_declared::text, '—'), v_sum_t5);
      end if;

      -- === Identité et environnement =====================================
      if coalesce(app.b2_get(v_lines[i], '6', 'numero_agrement'), '') = '' then
        return query select 'file.agreement_missing', 'error',
          'Le numéro d''agrément du type 6 est vide : les factures seraient tenues pour issues d''un logiciel non certifié.';
      elsif app.b2_get(v_lines[i], '6', 'numero_agrement') = 'TESTCNDA0100'
            and not v_comp.b2_test_mode then
        return query select 'file.test_agreement_in_production', 'error',
          'Le numéro générique TESTCNDA0100 ne doit jamais partir en production.';
      elsif app.b2_get(v_lines[i], '6', 'numero_agrement') <> 'TESTCNDA0100'
            and v_comp.b2_test_mode then
        return query select 'file.production_agreement_in_test', 'warning',
          'Le mode test est armé mais le fichier porte un numéro d''agrément de production.';
      end if;
    end if;

    if v_types[i] = '999' then
      v_declared := nullif(app.b2_get(v_lines[i], '999', 'volume_fichier'), '')::bigint;
      if coalesce(v_declared, -1) <> v_n then
        return query select 'file.declared_volume', 'error',
          format('La fin de fichier déclare %s enregistrement(s), le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_n);
      end if;

      -- ETS-DT-003 [99983] : nombre total de lots contenus dans le fichier.
      -- Sans lot groupé, cette zone valait toujours 1 et personne ne l'aurait
      -- vue fausse.
      v_declared := nullif(app.b2_get(v_lines[i], '999', 'nombre_lots'), '')::bigint;
      if coalesce(v_declared, -1) <> v_nb_lots then
        return query select 'file.declared_lot_count', 'error',
          format('La fin de fichier déclare %s lot(s), le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_nb_lots);
      end if;
    end if;
  end loop;

  -- Zone de message du type 000 : « Nom du logiciel et N° de version complet »
  -- (volet technique § 1.2.4). C'est par elle que le CNDA identifie les flux.
  if coalesce(app.b2_get(v_lines[1], '000', 'zone_message'), '') = '' then
    return query select 'file.software_identity_missing', 'error',
      'La zone de message du type 000 est vide : elle doit porter le nom du logiciel et son numéro de version.';
  elsif app.b2_get(v_lines[1], '000', 'zone_message') !~ '[0-9]' then
    return query select 'file.software_version_missing', 'warning',
      format('La zone de message porte « %s » : le volet technique attend le nom du logiciel SUIVI de son numéro de version.',
             app.b2_get(v_lines[1], '000', 'zone_message'));
  end if;

  if coalesce(app.b2_get(v_lines[1], '000', 'identification_fichier'), '') = '' then
    return query select 'file.identifier_missing', 'error',
      'L''identification de fichier (type 000, positions 50-55) est vide : le plan de tests du CNDA la réclame et les retours s''y rattachent.';
  end if;

  -- === Le lot ==============================================================
  --
  -- « Le serveur Frontal archive les lots reçus sur une période de 160 jours.
  --   Pendant toute cette période de rétention, il convient de faire évoluer le
  --   n° de lot à chaque transmission. »
  v_lot := coalesce(substring(v_batch.number from '[0-9]+$'), '');
  if v_lot <> '' and exists (
    select 1 from public.transmission_batches b
    where b.company_id = v_company
      and b.id <> p_batch_id
      and b.sent_at is not null
      and b.sent_at > now() - interval '160 days'
      and coalesce(substring(b.number from '[0-9]+$'), '') ~ '^[0-9]+$'
      and substring(b.number from '[0-9]+$')::bigint = v_lot::bigint
  ) then
    return query select 'batch.number_reused', 'error',
      format('Le rang de lot %s a déjà été transmis dans les 160 derniers jours : le serveur Frontal le refusera.',
             v_lot::bigint);
  end if;

  -- « Le serveur Frontal n'accepte pas les lots dont la date de création est
  --   antérieure à plus de 90 jours par rapport à leur date de transmission. »
  if v_batch.prepared_at < now() - interval '90 days' then
    return query select 'batch.too_old', 'error',
      'Ce lot a été préparé il y a plus de 90 jours : le serveur Frontal le refusera.';
  end if;

  -- === Ce qui reste à confirmer ===========================================
  select count(*) into v_gaps from public.b2_layout_gaps();
  if v_gaps > 0 then
    return query select 'layout.unconfirmed', 'warning',
      format('%s position(s) du plan B2 restent à confirmer contre la norme de juin 2007.', v_gaps);
  end if;

  return;
end
$$;
