\echo '-- 44 : le prix unitaire du kilomètre et le 606b viennent du moteur tarifaire'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Les onze fichiers transmis au CNDA le 18/09/2026 portent 000000 en prix
-- unitaire du kilomètre (type 4T, position 63) : le sérialiseur lisait une
-- colonne du trajet que seule la saisie manuelle remplit. Le 606b des cas 19
-- et 23 avait la même cause : majoration « aucune » pour un trajet de nuit,
-- case FX1 cochée pour un flux transmis en FX2.
--
-- Ce fichier rejoue, depuis la bibliothèque de cas, les cas du cahier qui
-- portent un document papier — 15, 16, 19, 22, 23 — et le cas 03 de référence.
-- Il éprouve, pour chacun :
--   · le tarif kilométrique du barème, et sa cohérence avec le montant calculé ;
--   · la majoration de chaque trajet dans la charge utile du 606b ;
--   · le forfait effectif (FX2 dès qu'un trajet est éligible Grande Ville) ;
-- puis, pour les cas passés en lot (03, 19, 23), les zones du type 4T.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  -- Les majorations attendues, trajet par trajet, lues dans le cahier :
  -- nuit à partir de 20 h, samedi dès 12 h, dimanche, 14 juillet.
  c_attendu constant jsonb := '{
    "03": ["aucune"],
    "15": ["aucune", "nuit", "ferie"],
    "16": ["aucune", "ferie", "ferie", "aucune", "nuit"],
    "19": ["nuit", "ferie"],
    "22": ["ferie", "nuit", "nuit", "ferie"],
    "23": ["aucune"]
  }';
  -- Tarif kilométrique de l'Isère, département d'ADS des deux véhicules du
  -- cahier (annexe 2 de la convention-cadre du 29/07/2025).
  c_isere constant bigint := 122;
  v_cas     text;
  v_inv     public.invoices;
  v_pay     jsonb;
  v_t       jsonb;
  v_prix    record;
  v_lues    text[];
  v_voulues text[];
  v_pct     int[];
  v_sup     text[];
begin
  foreach v_cas in array array['03', '15', '16', '19', '22', '23'] loop
    v_inv := public.cnda_prepare_case(v_cas, 'Suite 44 — cas ' || v_cas);
    v_pay := public.b2_invoice_payload(v_inv.id);

    assert jsonb_array_length(v_pay -> 'transports') = jsonb_array_length(c_attendu -> v_cas),
      format('Cas %s : %s trajet(s) dans la charge utile, %s attendu(s).', v_cas,
             jsonb_array_length(v_pay -> 'transports'), jsonb_array_length(c_attendu -> v_cas));

    for v_t in select * from jsonb_array_elements(v_pay -> 'transports') loop
      assert (v_t ->> 'km_rate_cents')::bigint = c_isere,
        format('Cas %s : tarif kilométrique du 606b %s, attendu %s (barème de l''Isère).',
               v_cas, coalesce(v_t ->> 'km_rate_cents', 'vide'), c_isere);
      assert app.trip_km_unit_cents((v_t ->> 'id')::uuid) = c_isere,
        format('Cas %s : app.trip_km_unit_cents ne rend pas le barème.', v_cas);

      -- Le tarif rendu est bien celui que le moteur multiplie : sur un trajet
      -- sans majoration, sans abattement ni coefficient de retour à vide, le
      -- montant kilométrique vaut exactement tarif × kilomètres facturés.
      select * into v_prix from app.trip_pricing((v_t ->> 'id')::uuid, 'fx1');
      if v_prix.surcharge = 'aucune' and v_prix.abatement_pct = 0
         and not (v_t ->> 'empty_leg_hospitalisation')::boolean then
        assert v_prix.km_cents = round(v_prix.billable_km * c_isere),
          format('Cas %s : le moteur calcule %s centimes pour %s km facturés, le tarif rendu en donnerait %s.',
                 v_cas, v_prix.km_cents, v_prix.billable_km, round(v_prix.billable_km * c_isere));
      end if;

      -- La majoration du 606b est celle du moteur, pas la colonne du trajet.
      assert v_t ->> 'surcharge_kind' = v_prix.surcharge::text,
        format('Cas %s : majoration du 606b « %s », le moteur dit « %s ».',
               v_cas, v_t ->> 'surcharge_kind', v_prix.surcharge);
    end loop;

    select array_agg(x ->> 'surcharge_kind' order by n) into v_lues
      from jsonb_array_elements(v_pay -> 'transports') with ordinality as a(x, n);
    select array_agg(x order by n) into v_voulues
      from jsonb_array_elements_text(c_attendu -> v_cas) with ordinality as a(x, n);
    assert v_lues = v_voulues,
      format('Cas %s : majorations %s, le cahier en demande %s.', v_cas, v_lues, v_voulues);

    assert v_pay -> 'invoice' ->> 'forfait_kind' = case when v_cas in ('02', '03', '04', '11', '14', '16', '17', '18', '19', '20', '21', '22', '23') then 'fx2' else 'fx1' end,
      format('Cas %s : forfait %s sur le 606b.', v_cas, v_pay -> 'invoice' ->> 'forfait_kind');

    perform set_config('t44.cas' || v_cas, v_inv.id::text, true);
  end loop;

  -- Le cas 16 : taux d'abattement du moteur et suppléments complets, trajet
  -- par trajet (2 malades seul au-delà du seuil, 2 malades, 2 malades, 4 malades
  -- seul, 1 malade).
  v_pay := public.b2_invoice_payload(current_setting('t44.cas16')::uuid);
  select array_agg((x ->> 'shared_discount_percent')::int order by n),
         array_agg(x ->> 'local_supplement_code' order by n)
    into v_pct, v_sup
    from jsonb_array_elements(v_pay -> 'transports') with ordinality as a(x, n);
  assert v_pct = array[5, 23, 23, 5, 0],
    format('Cas 16 : taux d''abattement du 606b %s, attendu {5,23,23,5,0}.', v_pct);
  assert v_sup[1] is null and v_sup[2] = '01 - 03' and v_sup[5] = '01 - 03',
    format('Cas 16 : suppléments du 606b %s, attendu « 01 - 03 » à partir du trajet 2.', v_sup);

  -- Le cas 23 : l'établissement d'origine éligible au forfait Grande Ville
  -- garde son FINESS dans la charge utile.
  v_pay := public.b2_invoice_payload(current_setting('t44.cas23')::uuid);
  assert v_pay -> 'transports' -> 0 ->> 'origin_finess' = '690123456',
    'Cas 23 : le FINESS de l''établissement d''origine manque au 606b.';
end
$$;

-- ---------------------------------------------------------------------------
-- Le type 4T des cas passés en lot.
-- ---------------------------------------------------------------------------
do $$
declare
  v_cas  text;
  v_bat  public.transmission_batches;
  v_4t   text;
  v_file public.transmission_files;
  v_again public.transmission_files;
begin
  foreach v_cas in array array['03', '19', '23'] loop
    perform public.transition_invoice(current_setting('t44.cas' || v_cas)::uuid, 'a_facturer');
    v_bat := public.create_transmission_batch(array[current_setting('t44.cas' || v_cas)::uuid]);
    select f.content into v_4t from public.b2_flow(v_bat.id) f where f.record_type = '4T';

    -- Nouvelle convention : le 4T ne porte plus ni forfait, ni prix du
    -- kilomètre, ni kilomètres (Annexe 29 du 21/07/2021, règle 4T_001 ;
    -- Annexe 30 : 4T tout à zéro). Le tarif kilométrique du moteur est éprouvé
    -- plus haut ; dans le fichier, il vit dans l'acte KXN.
    assert substring(v_4t from 50 for 74) ~ '^0{74}$',
      format('Cas %s : le 4T doit être à zéro de 50 à 123, lu « %s ».', v_cas, substring(v_4t from 50 for 74));
    assert exists (select 1 from public.b2_flow(v_bat.id) f
                   where f.record_type = '4' and btrim(substring(f.content from 74 for 5)) = 'KXN'
                     and substring(f.content from 89 for 7)::bigint > 0),
      format('Cas %s : les kilomètres doivent être facturés par un acte KXN.', v_cas);

    if v_cas = '23' then
      -- Le forfait Grande Ville est l'acte FX2 du 4A, à 28,00 €.
      assert exists (select 1 from public.b2_flow(v_bat.id) f
                     where f.record_type = '4A' and btrim(substring(f.content from 74 for 5)) = 'FX2'
                       and substring(f.content from 89 for 7) = '0002800'),
        'Cas 23 : le 4A doit porter le forfait Grande Ville FX2 à 28,00 € (0002800).';
    end if;

    -- Un fichier construit ne se reconstruit pas : c'est ce qui garantit que
    -- les flux déjà transmis restent ce qu'ils étaient.
    v_file := public.build_b2_file(v_bat.id);
    v_again := public.build_b2_file(v_bat.id);
    assert v_again.id = v_file.id and v_again.sha256 = v_file.sha256 and v_again.content = v_file.content,
      format('Cas %s : un second appel a reconstruit le fichier du lot.', v_cas);
  end loop;
end
$$;

reset role;
rollback;

\echo '   ok'
