-- =============================================================================
-- Corrections de la bibliothèque de cas CNDA contre le cahier v03.00.00.
--
-- CE N'EST PAS UNE MIGRATION. Le fichier vit hors de supabase/migrations : ni
-- `db push` ni la suite de tests ne l'appliquent. Il se joue à la main sur une
-- base locale, et ne deviendra une migration qu'avec l'accord de HK INVEST.
--
--   psql -d <base locale> -v ON_ERROR_STOP=1 -f supabase/cnda/corrections_bibliotheque_v03.sql
--
-- SOURCE UNIQUE : « Cahier de Test_Facturation B2 NC TAXIS v03.00.00 » du
-- package CNDA, SHA-256 43beba81f10c8ef4…, lu page par page. Le plan de tests
-- Rev6 décide des cas ; le cahier décide de leur contenu. Rien d'autre.
--
-- TROIS ÉCARTS, ET SEULEMENT EUX
--
--   1. Cas 15 (p. 24-25) : les adresses des trois trajets étaient interverties.
--      Le cahier écrit « Rue de la Gare, 38300 Bourgoin-Jallieu » d'un côté,
--      « CH de Valence, 179 Bd Maréchal Juin, 26000 Valence » de l'autre. Les
--      codes INSEE, dates, heures, distances et le reste étaient justes. Les
--      adresses ne partent pas dans le B2 ; elles vont sur le support papier.
--
--   2. Sens aller/retour : `cnda_case_draft()` l'ALTERNAIT d'un trajet à
--      l'autre. Le cahier ne l'énonce jamais, et les cas 19 et 22 répètent le
--      même trajet Grenoble → Bourgoin : l'alternance y écrivait « retour ».
--      Le sens se lit désormais dans la géographie du cahier : est un retour
--      le trajet qui ramène au point de départ du premier trajet du cas, tout
--      autre est un aller. La valeur reste marquée « à vérifier » dans la
--      charge utile. Le sens ne va dans aucun champ B2 : il sert au support
--      papier et au contrôle de complétude. Le contrôle de chaînage du cas
--      NP 01 compare les codes INSEE, pas le sens : il n'est pas touché.
--
--   3. Cas 16 (p. 27-28) : la bibliothèque posait un taux de 100 % que le
--      cahier ne donne pas (il écrit « Nature d'assurance : Maternité » et
--      « Date de maternité (DPG) : 01/02/2025 », sans taux ni exonération). Le
--      taux est retiré : à vérifier dans la norme B2, à saisir. Aucun code
--      d'exonération n'est cherché ni posé.
-- =============================================================================

begin;

-- --- 1. Cas 15 : adresses du cahier, p. 24-25 --------------------------------
update public.cnda_case_library l
   set scenario = jsonb_set(l.scenario, '{transports}', (
         select jsonb_agg(
                  t.trajet
                  || case when t.trajet ->> 'origin_insee' = '38053'
                       then jsonb_build_object(
                              'origin_address',      'Rue de la Gare, 38300 Bourgoin-Jallieu',
                              'destination_address', 'CH de Valence, 179 Bd Maréchal Juin, 26000 Valence')
                       else jsonb_build_object(
                              'origin_address',      'CH de Valence, 179 Bd Maréchal Juin, 26000 Valence',
                              'destination_address', 'Rue de la Gare, 38300 Bourgoin-Jallieu')
                     end
                  order by t.rang)
           from jsonb_array_elements(l.scenario -> 'transports') with ordinality as t(trajet, rang)))
 where l.case_code = '15';

-- --- 3. Cas 16 : pas de taux que le cahier ne donne pas ----------------------
update public.cnda_case_library l
   set scenario = jsonb_set(l.scenario, '{coverage_rate}', 'null'::jsonb),
       note = 'Cahier v03.00.00 p. 27 : Nature d''assurance Maternité, DPG 01/02/2025. '
           || 'Taux de prise en charge et exonération non déterminés par le cahier : '
           || 'à vérifier dans la norme B2, à saisir.'
 where l.case_code = '16';

-- --- 2. Le sens du trajet, lu dans la géographie du cahier -------------------
--
-- Corps identique à 20260903130000_publisher_identity_and_mode_guard, au calcul
-- du sens près et à la clé « a_verifier » de la charge utile.
create or replace function public.cnda_case_draft(p_case_code text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company  uuid := app.current_company_id();
  v_comp     public.companies;
  v_case     public.cnda_case_library;
  v_scen     jsonb;
  v_patient  public.patients;
  v_vehicle  public.vehicles;
  v_driver   uuid;
  v_presc    uuid;
  v_fund     uuid;
  v_mutual   uuid;
  v_tp       text;
  v_trip     jsonb;
  v_trips    jsonb := '[]'::jsonb;
  v_rang     integer := 0;
  v_first    date;
  v_depart   text;
begin
  if v_company is null then
    raise exception 'authentication required'
      using errcode = '28000', hint = 'not_authenticated';
  end if;

  select * into v_comp from public.companies c where c.id = v_company;

  -- LA PORTE QUE LE MODE EXAMEN FERME.
  if v_comp.cnda_mode = 'examen' then
    raise exception 'pre-filled cases are refused during the conformity examination'
      using errcode = '23514', hint = 'cnda_exam_mode';
  end if;

  -- La bibliothèque est un outil de RECETTE : mode test obligatoire.
  if not v_comp.b2_test_mode then
    raise exception 'the CNDA case library is a test-mode tool'
      using errcode = '23514', hint = 'cnda_library_test_mode_only';
  end if;

  select * into v_case from public.cnda_case_library l
  where l.case_code = btrim(coalesce(p_case_code, ''));
  if not found then
    raise exception 'unknown CNDA case %', p_case_code
      using errcode = 'P0002', hint = 'unknown_case';
  end if;
  v_scen := v_case.scenario;

  -- --- Résolution contre le référentiel de la société ---------------------
  select * into v_patient from public.patients p
  where p.company_id = v_company and p.first_name = (v_scen ->> 'beneficiary');
  if not found then
    raise exception 'beneficiary % is missing from the referential', v_scen ->> 'beneficiary'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  select * into v_vehicle from public.vehicles v
  where v.company_id = v_company and v.registration = (v_scen ->> 'vehicle');
  if not found then
    raise exception 'vehicle % is missing from the referential', v_scen ->> 'vehicle'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  select d.id into v_driver from public.drivers d
  where d.company_id = v_company and d.is_active order by d.created_at limit 1;
  select p.id into v_presc from public.prescribers p
  where p.company_id = v_company order by p.created_at limit 1;
  select f.id into v_fund from public.health_funds f
  where f.company_id = v_company and f.is_active order by f.created_at limit 1;

  if v_driver is null or v_presc is null or v_fund is null then
    raise exception 'the CNDA referential is incomplete (driver, prescriber or fund)'
      using errcode = 'P0002', hint = 'case_referential_incomplete';
  end if;

  v_tp := v_scen ->> 'tiers_payant';
  -- La mutuelle n'est rattachée qu'en tiers payant AMC.
  if v_tp = 'TP_AMO_AMC' then
    select m.id into v_mutual from public.mutuals m
    where m.company_id = v_company and m.is_active order by m.created_at limit 1;
    if v_mutual is null then
      raise exception 'this case needs a complementary insurer in the referential'
        using errcode = 'P0002', hint = 'case_referential_incomplete';
    end if;
  end if;

  -- --- Les trajets --------------------------------------------------------
  for v_trip in select * from jsonb_array_elements(v_scen -> 'transports')
  loop
    v_rang := v_rang + 1;
    if v_rang = 1 then
      v_first  := (v_trip ->> 'date')::date;
      v_depart := v_trip ->> 'origin_insee';
    end if;

    v_trips := v_trips || jsonb_build_array(jsonb_build_object(
      'origin_address',      v_trip ->> 'origin_address',
      'destination_address', v_trip ->> 'destination_address',
      'origin_insee',        v_trip ->> 'origin_insee',
      'destination_insee',   v_trip ->> 'destination_insee',
      'origin_finess',       coalesce(v_trip ->> 'origin_finess', ''),
      'destination_finess',  coalesce(v_trip ->> 'destination_finess', ''),
      -- L'heure est locale : le cahier écrit « 10h00 », pas un instant UTC.
      'departure_at', ((v_trip ->> 'date')::date
                       + (v_trip ->> 'departure')::time)
                      at time zone coalesce(v_comp.timezone, 'Europe/Paris'),
      'arrival_at',   ((v_trip ->> 'date')::date
                       + (v_trip ->> 'arrival')::time)
                      at time zone coalesce(v_comp.timezone, 'Europe/Paris'),
      -- Le cahier n'énonce pas le sens. Est un retour le trajet qui ramène au
      -- point de départ du premier trajet du cas ; tout autre est un aller.
      -- Cas 19 et 22 : Grenoble → Bourgoin à chaque fois, donc des allers.
      'direction', case
                     when v_rang > 1
                          and v_trip ->> 'destination_insee' = v_depart
                          and v_trip ->> 'origin_insee' <> v_depart
                       then 'retour'
                     else 'aller'
                   end,
      'distance_km',               (v_trip ->> 'distance_km')::numeric,
      'passenger_count',           (v_trip ->> 'passenger_count')::smallint,
      'local_supplement_codes',    v_trip -> 'supplements',
      'toll_cents',                (v_trip ->> 'toll_cents')::integer,
      'is_tpmr',                   (v_trip ->> 'is_tpmr')::boolean,
      'empty_leg_hospitalisation', (v_trip ->> 'empty_leg_hospitalisation')::boolean,
      'is_solo_long_distance',     (v_trip ->> 'is_solo_long_distance')::boolean,
      'grande_ville_eligible',     (v_trip ->> 'grande_ville_eligible')::boolean
    ));
  end loop;

  -- --- La charge utile de saisie ------------------------------------------
  return jsonb_build_object(
    'case_code', v_case.case_code,
    'label',     v_case.label,
    'note',      v_case.note,
    -- Ce que la saisie doit confirmer, le cahier ne le déterminant pas.
    'a_verifier', jsonb_build_array(
      'Sens aller/retour : non énoncé par le cahier, lu dans sa géographie — à vérifier sur le support papier.')
      || case when v_scen -> 'coverage_rate' is null or jsonb_typeof(v_scen -> 'coverage_rate') = 'null'
           then jsonb_build_array('Taux de prise en charge : non déterminé par le cahier — à vérifier dans la norme B2, à saisir.')
           else '[]'::jsonb end,
    'payload', jsonb_build_object(
      'beneficiary', jsonb_build_object(
        'id',                v_patient.id,
        'insurance_nature',  v_scen ->> 'insurance_nature',
        'payment_center',    coalesce(nullif(v_patient.payment_center, ''), 'CNDA TESTS')
      ),
      'prescriber', jsonb_build_object('id', v_presc),
      'driver',     jsonb_build_object('id', v_driver),
      'vehicle',    jsonb_build_object('id', v_vehicle.id),
      'prescription', jsonb_build_object(
        -- Date de prescription du mémento, commune à tous les cas.
        'issued_on',      '2025-07-01',
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'health_fund_id', v_fund,
        'mutual_id',      v_mutual,
        'maternity_date', v_scen ->> 'maternity_date'
      ),
      'transports', v_trips,
      'invoice', jsonb_build_object(
        'forfait_kind',   'fx1',
        'issued_on',      v_first,
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'advance_waiver', case v_tp
                            when 'TP_AMO_AMC' then 'totale'
                            when 'TP_AMO_SEUL' then 'partielle'
                            else 'aucune' end,
        'direct_payment', v_tp = 'HTP',
        'shared_transport_refused', (v_scen ->> 'shared_transport_refused')::boolean
      )
    )
  );
end
$$;

comment on function public.cnda_case_draft(text) is
  'Traduit un cas de la bibliothèque en charge utile de SAISIE, à relire et compléter. N''écrit rien, refuse en mode examen et hors mode test. Le sens des trajets est lu dans la géographie du cahier v03.00.00 et signalé « à vérifier ».';

commit;
