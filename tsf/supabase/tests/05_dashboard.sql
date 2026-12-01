\echo '-- 05 : tableau de bord = 8 / 3 / 5 / 1 sur le seed'

begin;
set local role authenticated;
do $login$ begin perform test.login('20000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  d record;
begin
  select * into d from public.dashboard_summary();

  assert d.transports_today  = 8, format('transports_today attendu 8, obtenu %s',  d.transports_today);
  assert d.upcoming          = 3, format('upcoming attendu 3, obtenu %s',          d.upcoming);
  assert d.to_invoice        = 5, format('to_invoice attendu 5, obtenu %s',        d.to_invoice);
  assert d.rejected_invoices = 1, format('rejected_invoices attendu 1, obtenu %s', d.rejected_invoices);

  -- Le seed contient une mission annulée aujourd'hui : elle ne doit compter
  -- dans aucun des deux compteurs de transport.
  assert (select count(*) from public.transport_jobs where status = 'annule') = 1,
    'La mission annulée du seed a disparu.';
end
$$;

-- Le tableau de bord est cloisonné : la société B a ses propres chiffres.
do $login$ begin perform test.login('21000000-0000-0000-0000-000000000001'); end $login$;
do $$
declare
  d record;
begin
  select * into d from public.dashboard_summary();
  assert d.transports_today = 1, 'Le tableau de bord de la société B est contaminé par la société A.';
  assert d.to_invoice       = 1, 'Le tableau de bord de la société B est contaminé par la société A.';
  assert d.rejected_invoices = 0, 'Le tableau de bord de la société B est contaminé par la société A.';
end
$$;

reset role;
rollback;

-- Sans session, aucune ligne : la fonction ne fuit rien.
begin;
set local role authenticated;
do $login$ begin perform test.logout(); end $login$;
do $$
begin
  assert (select count(*) from public.dashboard_summary()) = 0,
    'dashboard_summary() renvoie des données sans session.';
end
$$;
reset role;
rollback;

-- Le fuseau appliqué est celui de la société, pas celui du serveur.
begin;
do $$
declare
  c_zone   constant text := 'Pacific/Auckland';
  v_today_paris date := (now() at time zone 'Europe/Paris')::date;
  v_expected_today    integer;
  v_expected_upcoming integer;
  d record;
begin
  update public.companies set timezone = c_zone
   where id = '10000000-0000-0000-0000-000000000001';

  -- Ce que le fuseau de la SOCIÉTÉ implique, calculé indépendamment.
  select count(*) filter (where (j.scheduled_at at time zone c_zone)::date
                                = (now() at time zone c_zone)::date),
         count(*) filter (where (j.scheduled_at at time zone c_zone)::date
                                > (now() at time zone c_zone)::date)
    into v_expected_today, v_expected_upcoming
  from public.transport_jobs j
  where j.company_id = '10000000-0000-0000-0000-000000000001'
    and j.status <> 'annule';

  perform set_config('request.jwt.claims',
    '{"sub":"20000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
  set local role authenticated;
  select * into d from public.dashboard_summary();
  reset role;

  -- L'invariant est que le découpage suit le fuseau de la SOCIÉTÉ, pas celui
  -- du serveur.
  --
  -- Ni un plafond chiffré ni une conservation ne le disaient. Un plafond
  -- mesurait la taille du jeu de démonstration ; et le total n'est PAS
  -- conservé, puisqu'un décalage vers l'est fait légitimement entrer dans
  -- « aujourd'hui » des trajets de la veille. Comparer à un calcul mené
  -- séparément dans le même fuseau reste vrai quel que soit le contenu de la
  -- base, résidus des tests d'intégration compris.
  assert d.transports_today = v_expected_today,
    format('Missions du jour : %s attendues dans %s, obtenu %s.',
           v_expected_today, c_zone, d.transports_today);
  assert d.upcoming = v_expected_upcoming,
    format('Missions à venir : %s attendues dans %s, obtenu %s.',
           v_expected_upcoming, c_zone, d.upcoming);
  assert v_today_paris is not null;
end
$$;
rollback;
\echo '   ok'
