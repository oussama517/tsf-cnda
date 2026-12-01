-- =============================================================================
-- 20260915160000_numero_emetteur_sur_14_chiffres
-- Le numéro émetteur s'écrit sur 14 chiffres, dans le type 000 comme dans le
-- sujet SMTP — et c'est le même.
-- Rollback : supabase/rollback/20260915160000_numero_emetteur_sur_14_chiffres.sql
--
-- CE QUI S'EST PASSÉ
--
-- Premier envoi de la campagne VALID-PTV-001 (test § 6.5), le 15/09/2026 : le
-- frontal de Validation a répondu en vingt secondes SERVICE/REJET_SMTP, code
-- 1062 — « 2ème sous-champ du sujet absent ou de longueur différente de 14
-- caractères » — sur « IR/992521013/…/00001 ».
--
-- CE QUE DISENT LES TEXTES
--
--   * ETS-DT-001 v01.52.00 § 4.1.6.1 : « exercice » est le numéro émetteur du
--     fichier, « identique au champ émetteur du type 000 du fichier et donc
--     numérique » ;
--   * ETS-DT-001, rejets 1062 (14 caractères), 2111 (« T000 : numéro
--     d'émetteur non numérique »), 2112 (« différent du champ exercice ») et
--     2211 (« T999 : numéro émetteur différent du type 000 ») ;
--   * cahier de test CNDA NC Taxis v03.00.00 : le test technique remplace le
--     numéro d'émetteur « Type 0 Pos. 6-19 » par XXXXXXXXXXXXXX pour obtenir
--     le 2111 — le champ normal est donc numérique sur ses 14 positions.
--
-- Or le plan portait le numéro d'émetteur du type 000 en alphanumérique
-- (« 992521013 » suivi de cinq espaces : non numérique, donc 2111 sitôt le
-- sujet corrigé), celui du type 999 en numérique (« 00000992521013 »), et le
-- sujet le numéro brut sur neuf chiffres. Les trois sont désormais la même
-- chaîne de 14 chiffres, cadrée à droite, complétée de zéros.
--
-- CE QUE CETTE MIGRATION CHANGE
--
--   1. le plan : type 000, numéro d'émetteur, en « N » comme au type 999 ;
--   2. b2_smtp_envelope : l'exercice est LU dans le type 000 du fichier, et
--      refusé s'il ne fait pas 14 chiffres — un fichier produit avant cette
--      migration (émetteur à espaces) ne peut plus partir, il faut le
--      reconstruire ;
--   3. b2_technical_test_file : ses « X » s'écrivent tels quels ; par le plan,
--      un champ « N » les aurait changés en zéros et privé le test technique
--      CNDA de son 2111.
-- =============================================================================

-- --- 1. Le plan --------------------------------------------------------------
update public.b2_field_layout
   set kind = 'N',
       source = 'Norme B2 juin 2007, type 000 ; ETS-DT-001 v01.52.00 (rejets 1062, 2111, 2112) ; cahier de test CNDA NC Taxis v03.00.00 (type 0 pos. 6-19)'
 where record_type = '000' and field_key = 'numero_emetteur';

-- --- 2. Le sujet -------------------------------------------------------------
create or replace function public.b2_smtp_envelope(p_batch_id uuid)
returns table (
  subject             text,
  compostage          text,
  exercice            text,
  invoice_count       integer,
  content_description text,
  recipient_address   text,
  is_test             boolean,
  encryption_software_id text
)
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_company   public.companies;
  v_batch     public.transmission_batches;
  v_exercice  text;
  v_count     integer;
  v_compost   text := app.new_compostage();
  v_dest      text;
  v_domaine   text;
  v_head      text;
begin
  select b.* into v_batch from public.transmission_batches b where b.id = p_batch_id;
  if not found then
    raise exception 'batch not found'
      using errcode = 'P0002', hint = 'batch_not_found';
  end if;
  select c.* into v_company from public.companies c where c.id = v_batch.company_id;

  -- « exercice » = numéro émetteur du type 000, « identique au champ émetteur
  -- du type 000 du fichier et donc numérique », sur 14 caractères (ETS-DT-001
  -- § 4.1.6.1, rejets 1062 et 2112). Quand le fichier existe, on le LIT dans
  -- son type 000 : c'est ce qui part, et l'identité devient une évidence plutôt
  -- qu'une coïncidence entre deux calculs.
  select split_part(f.content, E'\n', 1) into v_head
  from public.transmission_files f
  where f.batch_id = p_batch_id
     or f.id in (select fb.file_id from public.transmission_file_batches fb where fb.batch_id = p_batch_id)
  limit 1;
  if v_head is not null then
    v_exercice := substring(v_head from 6 for 14);
  else
    -- Avant le fichier : la même source que le sérialiseur, cadrée comme lui.
    v_exercice := regexp_replace(coalesce(
      nullif(btrim(coalesce(v_company.b2_emitter_number, '')), ''),
      coalesce(v_company.am_number, '')), '[^0-9]', '', 'g');
    if v_exercice = '' then
      raise exception 'the emitter number is empty, the SMTP subject cannot be composed'
        using errcode = '22023', hint = 'smtp_subject_exercice';
    end if;
    v_exercice := lpad(v_exercice, 14, '0');
  end if;
  if v_exercice !~ '^[0-9]{14}$' then
    raise exception 'the type 000 emitter number « % » is not 14 digits: rebuild the B2 file (ETS-DT-001, rejects 1062 and 2111)', v_exercice
      using errcode = '23514', hint = 'smtp_subject_exercice_format';
  end if;

  -- « nnnnn » = « nombre de factures électroniques contenues dans le FICHIER
  -- inclus dans le message SMTP », et « le nombre de factures est identique
  -- entre l'en-tête SMTP et le nombre de factures du fichier logique »
  -- (ETS-DT-001 § 4.1.6.1). Sur un fichier groupé, compter les seules factures
  -- du lot d'ancrage annoncerait moins que ce que le fichier porte.
  select count(*)::integer into v_count
  from public.transmission_batch_invoices bi
  where bi.batch_id = any (
    -- Les lots du fichier auquel ce lot appartient. Avant que le fichier ne
    -- soit produit, il n'y a que ce lot — et c'est correct : le sujet se
    -- calcule alors sur ce qui partira.
    coalesce(
      (select array_agg(fb2.batch_id)
       from public.transmission_file_batches fb1
       join public.transmission_file_batches fb2 on fb2.file_id = fb1.file_id
       where fb1.batch_id = p_batch_id),
      array[p_batch_id]
    )
  );
  if v_count = 0 then
    raise exception 'the batch carries no invoice'
      using errcode = '23514', hint = 'batch_without_invoice';
  end if;

  v_dest := app.b2_company_recipient_number(v_company);

  -- ETS-DT-001 § 4.1.3 : XXYYY@YYY.XX.rss.fr, le grand régime en position 34-35
  -- du type 000 et l'organisme en position 17-19 du type 1. Le numéro composé
  -- porte les deux : caractères 7-8 et 12-14.
  --
  -- « rss.fr » vient du document, ce n'est pas une invention ; il reste
  -- surchargeable, le réseau de recette pouvant employer un autre domaine.
  v_domaine := coalesce(nullif(btrim(coalesce(v_company.b2_settings ->> 'domaine_rsv', '')), ''),
                        'rss.fr');

  return query select
    -- Le « vvvvvv » des cliniques est absent : ETS-DT-001 § 4.1.6.1 le dit
    -- « inexistant pour les flux IR ».
    'IR/' || v_exercice || '/' || v_compost || '/' || lpad(v_count::text, 5, '0'),
    v_compost,
    v_exercice,
    v_count,
    -- ETS-DT-001 § 6.3.2 : les messages de test ne diffèrent des flux réels
    -- QUE par ce champ. La compression n'étant pas encore implémentée, le
    -- suffixe « /Z » ne peut pas être annoncé — l'annoncer à tort vaudrait un
    -- message de service 1031.
    case when v_company.b2_test_mode then 'IRISTEST/B2' else 'IRIS/B2' end,
    substring(v_dest from 7 for 2) || substring(v_dest from 12 for 3)
      || '@' || substring(v_dest from 12 for 3)
      || '.' || substring(v_dest from 7 for 2)
      || '.' || v_domaine,
    v_company.b2_test_mode,
    -- ETS-DT-001 § 4.1.6.1 : porté en en-tête « X-SV_CHIFFREMENT ». Vide tant
    -- que le GIE ne l'a pas attribué, et l'en-tête est alors omis plutôt que
    -- renseigné d'une valeur creuse.
    coalesce(v_company.gie_encryption_software_id, '');
end
$$;


revoke all on function public.b2_smtp_envelope(uuid) from public, anon;
grant execute on function public.b2_smtp_envelope(uuid) to authenticated, service_role;

-- --- 3. Le test technique CNDA ----------------------------------------------
create or replace function public.b2_technical_test_file(p_batch_id uuid)
returns table (
  filename     text,
  content      text,
  record_count integer,
  altered_from text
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
  v_head    text;
  v_rest    text;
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
  if not v_comp.b2_test_mode then
    raise exception 'the technical test file cannot be produced outside test mode'
      using errcode = '23514', hint = 'technical_test_outside_test_mode';
  end if;

  select * into v_file from public.transmission_files f where f.batch_id = p_batch_id;
  if not found then
    raise exception 'no B2 file has been produced for this batch'
      using errcode = 'P0002', hint = 'b2_file_missing';
  end if;

  -- Seul l'en-tête est altéré : le reste du fichier part tel qu'il a été
  -- produit. C'est bien le type 000 que le frontal contrôle en premier, et
  -- c'est son rejet qui déclenche le message de service attendu.
  v_head := split_part(v_file.content, E'\n', 1);
  v_rest := substring(v_file.content from length(v_head) + 2);

  return query select
    replace(v_file.filename, '.b2', '-TECH.b2'),
    -- Écrits tels quels : par le plan, un champ « N » ferait de ces X des zéros.
    overlay(v_head placing repeat('X', 14) from 6 for 14)
      || case when v_rest = '' then '' else E'\n' || v_rest end,
    v_file.record_count,
    btrim(substring(v_head from 6 for 14));
end
$$;


revoke all on function public.b2_technical_test_file(uuid) from public, anon;
grant execute on function public.b2_technical_test_file(uuid) to authenticated, service_role;
