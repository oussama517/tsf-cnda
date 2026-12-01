-- =============================================================================
-- fixtures.sql — données supplémentaires réservées aux tests.
--
-- Volontairement séparé de seed.sql : le seed de développement doit rester
-- exactement le jeu documenté (8/3/5/1) pour une seule société. Les tests
-- d'isolation ont besoin d'une seconde société et d'un rôle non-administrateur,
-- qui n'ont rien à faire dans un environnement de développement.
-- =============================================================================

do $fixtures$
declare
  c_company_a constant uuid := '10000000-0000-0000-0000-000000000001';
  c_company_b constant uuid := '11000000-0000-0000-0000-000000000002';
  c_driver_a  constant uuid := '20000000-0000-0000-0000-000000000002';
  c_admin_b   constant uuid := '21000000-0000-0000-0000-000000000001';
  v_today     date := (now() at time zone 'Europe/Paris')::date;
  v_year      text := to_char(now(), 'YYYY');
begin
  if exists (select 1 from public.companies where id = c_company_b) then
    -- Les fixtures existent déjà, mais sur une base persistante leurs dates
    -- se périment comme celles du seed : le transport de la société B, créé
    -- « aujourd'hui » lors d'une exécution précédente, appartient au passé le
    -- lendemain. Le tableau de bord de B tomberait alors à zéro et le test
    -- d'isolation accuserait à tort une contamination par la société A.
    -- On réancre plutôt que de ne rien faire.
    update public.transport_jobs
       set scheduled_at = ((v_today + time '10:00') at time zone 'Europe/Paris')
     where company_id = c_company_b;

    update public.invoices
       set issued_on = v_today
     where company_id = c_company_b;

    raise notice 'Fixtures déjà présentes : dates réancrées sur %.', v_today;
    return;
  end if;

  -- Chauffeur de la société A : sert à prouver qu'un rôle non-admin ne peut pas
  -- toucher aux paramètres de structure.
  -- created_at/updated_at explicites : voir la note de seed.sql.
  insert into auth.users (id, email, email_confirmed_at, created_at, updated_at)
  values (c_driver_a, 'chauffeur@tsf.fr', now(), now(), now());
  insert into public.profiles (id, company_id, username, first_name, last_name, phone, role)
  values (c_driver_a, c_company_a, 'chauffeur', 'Marc', 'Leroy', '06 55 66 77 88', 'driver');

  -- Société B, totalement distincte.
  insert into public.companies (id, name, siret, address, postal_code, city)
  values (c_company_b, 'Ambulances du Sud', '55555555500018',
          '3 quai du Port', '13002', 'Marseille');
  insert into public.company_activities (company_id, activity)
  values (c_company_b, 'ambulance');

  insert into auth.users (id, email, email_confirmed_at, created_at, updated_at)
  values (c_admin_b, 'admin.b@example.test', now(), now(), now());
  insert into public.profiles (id, company_id, username, first_name, last_name, phone, role)
  values (c_admin_b, c_company_b, 'adminb', 'Lucie', 'Fabre', '06 99 88 77 66', 'admin');

  insert into public.patients (id, company_id, first_name, last_name, phone, city, record_status)
  values ('31000000-0000-0000-0000-000000000001', c_company_b,
          'Hugo', 'Blanc', '06 10 20 30 40', 'Marseille', 'complet');

  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at
  )
  values ('51000000-0000-0000-0000-000000000001', c_company_b,
          '31000000-0000-0000-0000-000000000001', 'ambulance', 'planifie',
          '3 quai du Port, Marseille', 'Hôpital de la Timone',
          ((v_today + time '10:00') at time zone 'Europe/Paris'));

  insert into public.invoices (id, company_id, number, kind, status, title, amount_cents, issued_on)
  values ('71000000-0000-0000-0000-000000000001', c_company_b,
          'F-' || v_year || '-001', 'transport', 'a_facturer',
          'Transport sanitaire', 5500, v_today);

  raise notice 'Fixtures de test appliquées (société B + chauffeur société A).';
end
$fixtures$;
