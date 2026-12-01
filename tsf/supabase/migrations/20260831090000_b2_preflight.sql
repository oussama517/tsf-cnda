-- =============================================================================
-- 20260831090000_b2_preflight
-- Le contrôle du fichier AVANT l'envoi. § 3.2 de la spécification backend.
-- Rollback : supabase/rollback/20260831090000_b2_preflight.sql
--
-- CE QUI EXISTAIT, ET CE QUI MANQUAIT
--
-- `b2_invoice_readiness()` contrôle une FACTURE : ses données sont-elles
-- complètes et cohérentes. Rien ne contrôlait le FICHIER : sa structure, ses
-- totaux déclarés, son identité de logiciel, son numéro d'agrément, son numéro
-- de lot. Or c'est exactement ce que le serveur Frontal vérifie en premier, et
-- son rejet revient sous forme de message de service — deux jours plus tard,
-- sans que rien n'indique laquelle des quinze causes possibles s'applique.
--
-- Le manuel du CNDA est explicite sur ce point : à l'étape de pré-examen, « le
-- système déclenche les règles de contrôle de structure de la norme B2
-- (enchaînement des types, numéricité des champs, existence des codes actes) ».
-- Rien d'autre. Reproduire ces contrôles localement, c'est transformer un
-- aller-retour de deux jours en un message immédiat.
--
-- AUCUNE POSITION N'EST ÉCRITE EN DUR
--
-- Le validateur lit les zones par leur NOM, à travers le plan des
-- enregistrements — la même table que le générateur. Une position corrigée
-- profite donc aux deux, et le validateur ne peut pas diverger du fichier qu'il
-- contrôle.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Le lecteur de zone, contrepartie de `app.b2_set`.
--
-- Son absence obligeait tout code de contrôle à recopier des positions, ce que
-- le dépôt s'interdit partout ailleurs.
-- ---------------------------------------------------------------------------
create or replace function app.b2_get(
  p_record      text,
  p_record_type text,
  p_field_key   text
)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_field public.b2_field_layout;
begin
  select * into v_field
  from public.b2_field_layout l
  where l.record_type = p_record_type and l.field_key = p_field_key;

  if not found then
    raise exception 'unknown B2 field %.%', p_record_type, p_field_key
      using errcode = '22023', hint = 'unknown_b2_field';
  end if;

  return btrim(substring(p_record from v_field.start_pos for v_field.length));
end
$$;

comment on function app.b2_get(text, text, text) is
  'Lit une zone d''un enregistrement B2 par son nom, à travers le plan. Contrepartie de app.b2_set : aucune position n''est écrite en dur.';

revoke all on function app.b2_get(text, text, text) from public, anon;
grant execute on function app.b2_get(text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le contrôle avant envoi.
--
-- Rend une liste d'anomalies, jamais une exception : l'appelant décide. Une
-- ERREUR interdit l'envoi ; un AVERTISSEMENT se lit et se décide.
--
-- Chaque anomalie porte un code stable, pour que l'interface puisse la
-- présenter sans analyser du texte libre — même contrat que
-- `b2_invoice_readiness()`.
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

comment on function public.b2_file_preflight(uuid) is
  'Contrôle du fichier B2 avant envoi : structure, cohérence des totaux déclarés, identité du logiciel, numéro d''agrément, numéro et âge du lot. Reproduit localement ce que le serveur Frontal vérifie en premier, dont le rejet ne revient qu''en message de service.';

revoke all on function public.b2_file_preflight(uuid) from public, anon;
grant execute on function public.b2_file_preflight(uuid) to authenticated, service_role;
