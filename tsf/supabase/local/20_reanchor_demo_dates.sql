-- =============================================================================
-- Réancre les dates du jeu de démonstration sur la journée courante.
--
-- POURQUOI CE FICHIER EXISTE
--
-- `seed.sql` place 8 transports « aujourd'hui » et 3 les jours suivants, en
-- calculant ces dates au moment où il s'exécute. Elles sont donc figées à la
-- date d'application du seed. Le lendemain, le tableau de bord ne montre plus
-- 8 / 3 / 5 / 1 mais 1 / 2 / 5 / 1 : les transports du jour sont devenus ceux
-- d'hier. Ce n'est pas un défaut du moteur — un transport vieillit — mais c'est
-- indésirable pour un jeu de démonstration censé rester représentatif, et cela
-- fait échouer les tests sans que la cause soit lisible.
--
-- `supabase db reset` corrige le problème en réappliquant le seed, au prix de
-- la perte de toutes les autres données locales. Ce script fait la même chose
-- sans rien détruire : il décale l'ensemble des dates du jeu de démonstration
-- d'un même intervalle, ce qui préserve leurs écarts relatifs.
--
-- IDEMPOTENT : le décalage est nul si le seed est déjà ancré sur aujourd'hui.
--
-- Réservé au développement. Ne jamais l'appliquer à des données réelles : il
-- réécrirait des dates de transport, donc des faits.
-- =============================================================================

do $reanchor$
declare
  c_company constant uuid := '10000000-0000-0000-0000-000000000001';
  v_tz      text;
  v_today   date;
  v_anchor  date;
  v_shift   integer;
begin
  select c.timezone into v_tz from public.companies c where c.id = c_company;
  if v_tz is null then
    raise notice 'Société de démonstration absente : rien à réancrer.';
    return;
  end if;

  v_today := (now() at time zone v_tz)::date;

  -- L'ancre est un transport nommément désigné du jeu documenté, et non le plus
  -- ancien : la facture réservée aux tests d'intégration porte des transports
  -- volontairement antérieurs de trente jours, et les prendre pour ancre
  -- décalerait tout le jeu d'autant.
  select (j.scheduled_at at time zone v_tz)::date
    into v_anchor
  from public.transport_jobs j
  where j.id = '50000000-0000-0000-0000-000000000001';

  if v_anchor is null then
    raise notice 'Aucun transport de démonstration : rien à réancrer.';
    return;
  end if;

  v_shift := v_today - v_anchor;
  if v_shift = 0 then
    raise notice 'Jeu de démonstration déjà ancré sur %.', v_today;
    return;
  end if;

  -- Le même décalage partout : les écarts relatifs entre prescription,
  -- transport, facture et lot sont ce qui rend le jeu cohérent.
  update public.transport_jobs
     set scheduled_at = scheduled_at + make_interval(days => v_shift),
         departure_at = departure_at + make_interval(days => v_shift),
         arrival_at   = arrival_at   + make_interval(days => v_shift)
   where company_id = c_company;

  -- La facture d'intégration est un brouillon : son ancrage suit celui du reste
  -- du jeu, sinon ses transports vieilliraient seuls.
  update public.prescriptions
     set issued_on   = issued_on + v_shift,
         valid_until = valid_until + v_shift
   where company_id = c_company;

  -- Les factures VALIDÉES sont exclues, et pas seulement parce que le trigger
  -- d'immuabilité refuserait la mise à jour : une facture figée porte une date
  -- d'émission attestée, que rien ne doit décaler. Le confort d'un jeu de
  -- démonstration ne justifie pas de réécrire une pièce déjà émise.
  update public.invoices
     set issued_on = issued_on + v_shift
   where company_id = c_company
     and validated_at is null;

  update public.transmission_batches
     set prepared_at = prepared_at + make_interval(days => v_shift),
         sent_at     = sent_at + make_interval(days => v_shift)
   where company_id = c_company;

  update public.noemie_returns
     set received_on = received_on + v_shift
   where company_id = c_company;

  raise notice 'Jeu de démonstration réancré de % jour(s), de % vers %.',
    v_shift, v_anchor, v_today;
end
$reanchor$;
