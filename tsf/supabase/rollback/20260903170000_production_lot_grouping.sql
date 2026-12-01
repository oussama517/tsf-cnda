-- =============================================================================
-- Rollback de 20260903170000_production_lot_grouping.
--
-- Retire le regroupement des lots et rend au contrôle avant envoi sa lecture du
-- seul lot.
--
-- LA TABLE DE LIENS EST CONSERVÉE. La retirer effacerait la composition des
-- fichiers déjà produits, c'est-à-dire l'information qui dit quels lots sont
-- partis ensemble — précisément ce dont on a besoin pour rapprocher un retour.
-- Une table qui ne sert plus ne gêne personne ; une composition perdue ne se
-- reconstitue pas.
-- =============================================================================

drop function if exists public.build_b2_file_grouped(uuid[]);
drop function if exists public.b2_flow_for_file(uuid);
drop function if exists public.b2_flow_grouped(uuid[]);
drop function if exists public.groupable_batches();
drop function if exists app.batch_grouping_key(uuid);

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

  return v_row;
end
$$;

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

  select * into v_file from public.transmission_files f where f.batch_id = p_batch_id;
  if not found then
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
  from public.b2_flow(p_batch_id) f;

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
    if v_types[i] = '6' then
      v_declared := nullif(app.b2_get(v_lines[i], '6', 'nombre_factures'), '')::bigint;
      if coalesce(v_declared, -1) <> v_nb_t2 then
        return query select 'file.declared_invoice_count', 'error',
          format('Le pied de lot déclare %s facture(s), le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_nb_t2);
      end if;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'total_type_5'), '')::bigint;
      if coalesce(v_declared, -1) <> v_nb_t5 then
        return query select 'file.declared_type5_count', 'error',
          format('Le pied de lot déclare %s total(aux) de type 5, le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_nb_t5);
      end if;

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'nombre_lignes_actes'), '')::bigint;
      if coalesce(v_declared, -1) <> v_nb_actes then
        return query select 'file.declared_act_count', 'error',
          format('Le pied de lot déclare %s ligne(s) d''actes, le fichier en contient %s.',
                 coalesce(v_declared::text, '—'), v_nb_actes);
      end if;

      select coalesce(sum(nullif(app.b2_get(v_lines[o], '5', 'total_facture'), '')::bigint), 0)
        into v_sum_t5
      from unnest(v_types) with ordinality as t(ty, o)
      where ty = '5';

      v_declared := nullif(app.b2_get(v_lines[i], '6', 'montant_facture'), '')::bigint;
      if coalesce(v_declared, -1) <> v_sum_t5 then
        return query select 'file.declared_amount', 'error',
          format('Le pied de lot déclare %s centimes, la somme des factures vaut %s.',
                 coalesce(v_declared::text, '—'), v_sum_t5);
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
