-- =============================================================================
-- 20261214100000_subrogation_cas_15_16
-- CR du CNDA du 14/12/2026 : papier KO sur les cas 15 et 16, « la case subrogation n'est pas cochée ».
-- La bibliothèque ne posait jamais la subrogation (défaut faux) : les factures préremplies des cas
-- 15 et 16 sortent désormais avec la subrogation autorisée. Les autres cas sont inchangés.
-- Le fichier B2 ne porte pas la subrogation : il n'est pas touché.
-- Rollback : supabase/rollback/20261214100000_subrogation_cas_15_16.sql
-- =============================================================================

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

  -- La bibliothèque est un outil de RECETTE. `cnda_mode` a pour défaut
  -- « preexamen », de sorte que le seul contrôle précédent laissait une société
  -- de production préremplir ses factures avec les scénarios du cahier. Le mode
  -- test est la seconde condition, et elle manquait.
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
  --
  -- Un référentiel incomplet doit se DIRE. Sans cela, la saisie arriverait à
  -- l'écran avec des trous que personne ne saurait expliquer.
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
  -- La mutuelle n'est rattachée qu'en tiers payant AMC : ailleurs, elle ferait
  -- apparaître une part complémentaire que le cas ne prévoit pas.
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
      v_first := (v_trip ->> 'date')::date;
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
      -- Le sens alterne : le patient déposé quelque part y est repris, et
      -- c'est ce qu'éprouve le contrôle de chaînage du cas NP 01.
      'direction', case when v_rang % 2 = 1 then 'aller' else 'retour' end,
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
        -- FX1 par défaut : le forfait Grande Ville s'impose de lui-même dès
        -- qu'un trajet y ouvre droit, le § 9.2 rangeant les montants parmi les
        -- données non forçables.
        'forfait_kind',   'fx1',
        'issued_on',      v_first,
        'coverage_rate',  (v_scen ->> 'coverage_rate')::smallint,
        'advance_waiver', case v_tp
                            when 'TP_AMO_AMC' then 'totale'
                            when 'TP_AMO_SEUL' then 'partielle'
                            else 'aucune' end,
        'direct_payment', v_tp = 'HTP',
        -- CR CNDA du 14/12/2026 : « la case subrogation n'est pas cochée » (cas 15 et 16, en tiers
        -- payant). Les cas 19, 22 et 23 ont été acceptés tels quels : seuls 15 et 16 sont touchés.
        'subrogation',    v_tp <> 'HTP' and p_case_code in ('15', '16'),
        'shared_transport_refused', (v_scen ->> 'shared_transport_refused')::boolean
      )
    )
  );
end
$$;
