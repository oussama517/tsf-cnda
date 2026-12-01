-- =============================================================================
-- 20260830150000_weekend_surcharge
-- La majoration du samedi après-midi cesse d'être ignorée.
-- Rollback : supabase/rollback/20260830150000_weekend_surcharge.sql
--
-- CE QUE DIT LA CONVENTION, MOT POUR MOT
--
-- Arrêté du 29 juillet 2025, convention-cadre nationale, annexe 2 :
--
--   « Une majoration de 50 % du montant est appliquée sur l'ensemble des
--     composantes du tarif socle (forfait prise en charge et accompagnement,
--     forfait Grande Ville et tarif kilométrique) dès lors que le transport a
--     lieu :
--       - entre 20 heures et 8 heures, ce tarif s'applique intégralement
--         lorsque plus de la moitié du temps de transport en charge est
--         effectué entre 20 heures et 8 heures ;
--       - ou un week-end (samedi à compter de 12 heures (heure de prise en
--         charge du patient) et dimanche) ou un jour férié. »
--
-- DEUX RÈGLES DISTINCTES, ET C'EST TOUT LE PROBLÈME
--
-- La version précédente de `app.trip_time_context` n'en connaissait qu'une :
-- elle comptait les minutes, et statuait à la majorité de durée aussi bien pour
-- la nuit que pour le dimanche et les jours fériés. Deux défauts en découlaient.
--
--   1. Le SAMEDI n'était pas majoré du tout. Un patient pris en charge le
--      samedi à 14 heures était facturé au tarif de semaine.
--   2. Le week-end et les jours fériés étaient jugés à la majorité de durée
--      alors que la convention les juge à l'HEURE DE PRISE EN CHARGE, qu'elle
--      nomme explicitement. Un trajet commencé le dimanche à 23 h 40 et achevé
--      le lundi à 0 h 30 perdait sa majoration.
--
-- La règle de majorité de durée reste, mais pour la NUIT seule — c'est
-- littéralement ce que dit le texte, et rien d'autre.
--
-- CE QUE LE CAS 22 DÉMONTRE
--
-- Le cahier de test aligne quatre trajets qui n'existent que pour éprouver
-- cette frontière :
--
--   samedi 05/07 19 h 00 → 20 h 07   (7 minutes après 20 h : minorité de nuit)
--   samedi 12/07 19 h 50 → 20 h 57   (57 minutes après 20 h : majorité de nuit)
--   dimanche 20/07 07 h 00 → 08 h 07 (60 minutes avant 8 h : majorité de nuit)
--   dimanche 27/07 07 h 50 → 08 h 57 (10 minutes avant 8 h : minorité de nuit)
--
-- L'ancienne fonction rendait « aucune », « nuit », « férié », « férié ». La
-- nouvelle rend « férié » quatre fois : les quatre prises en charge ont lieu un
-- week-end, et la majoration est la même — 50 % — dans les quatre cas. Le cas
-- est bâti pour que la majorité de durée ne puisse pas, à elle seule, donner la
-- bonne réponse.
--
-- LE PARAMÈTRE PLUTÔT QUE LA CONSTANTE
--
-- L'heure de bascule du samedi rejoint `tariff_parameters` comme les bornes de
-- la nuit, déjà paramétrées. Une heure écrite en dur se corrigerait par un
-- déploiement ; une heure en table se corrige par un UPDATE, et s'affiche dans
-- l'écran de traçabilité qu'exige le § 2.7 du cahier de test. Son absence
-- retombe sur 12 heures, valeur de la convention.
--
-- CE QUE CETTE MIGRATION NE TRANCHE PAS
--
-- L'énumération `transport_surcharge` ne compte que trois valeurs — aucune,
-- nuit, férié — et le formulaire 606b ne coche qu'une case « N ou F ». Le
-- samedi majoré est donc rendu comme « férié », faute d'une quatrième valeur.
-- Le MONTANT est juste dans tous les cas, la convention ne prévoyant qu'un
-- taux ; c'est l'indicateur de période du type 4U qui reste à confirmer contre
-- le cahier des charges éditeurs. Ajouter une valeur à l'énumération sans cette
-- confirmation propagerait une supposition dans tout le schéma.
-- =============================================================================

create or replace function app.trip_time_context(
  p_departure timestamptz,
  p_arrival   timestamptz,
  p_timezone  text,
  p_department text default null
)
returns public.transport_surcharge
language plpgsql
stable
set search_path = ''
as $$
declare
  v_start timestamp := p_departure at time zone coalesce(p_timezone, 'Europe/Paris');
  v_end   timestamp := coalesce(p_arrival at time zone coalesce(p_timezone, 'Europe/Paris'),
                                p_departure at time zone coalesce(p_timezone, 'Europe/Paris'));
  v_night_from numeric := coalesce(app.tariff_numeric('nuit_heure_debut'), 20);
  v_night_to   numeric := coalesce(app.tariff_numeric('nuit_heure_fin'), 8);
  v_sat_from   numeric := coalesce(app.tariff_numeric('majoration_samedi_heure_debut'), 12);
  v_cursor timestamp;
  v_minutes_total integer := 0;
  v_minutes_night integer := 0;
  v_hour numeric;
  v_dow  integer;
begin
  if v_end < v_start then
    v_end := v_start;
  end if;

  -- --- Week-end et jour férié : l'heure de PRISE EN CHARGE, et elle seule ---
  --
  -- La convention nomme le critère : « samedi à compter de 12 heures (heure de
  -- prise en charge du patient) et dimanche ». Rien n'y dépend de la durée du
  -- trajet ni de l'heure d'arrivée. Un trajet qui déborde sur le lundi reste
  -- majoré, un trajet commencé le vendredi à 23 h ne l'est pas.
  v_dow := extract(dow from v_start);
  if v_dow = 0                                        -- dimanche
     or (v_dow = 6 and extract(hour from v_start) >= v_sat_from)  -- samedi ≥ 12 h
     or app.is_french_holiday(v_start::date, p_department) then
    return 'ferie';
  end if;

  -- --- Nuit : la majorité de la durée du transport en charge ---------------
  --
  -- Découpage minute par minute : la règle de majorité ne se déduit pas d'une
  -- comparaison d'heures quand le trajet franchit minuit ou change de jour.
  -- Un trajet en taxi dure des dizaines de minutes, jamais des jours : le coût
  -- reste négligeable et le résultat est exact.
  v_cursor := v_start;
  while v_cursor < v_end loop
    v_minutes_total := v_minutes_total + 1;
    v_hour := extract(hour from v_cursor);
    if v_hour >= v_night_from or v_hour < v_night_to then
      v_minutes_night := v_minutes_night + 1;
    end if;
    v_cursor := v_cursor + interval '1 minute';
  end loop;

  -- Trajet instantané ou sans heure d'arrivée : on statue sur l'instant de
  -- départ plutôt que de renvoyer « aucune » par défaut.
  if v_minutes_total = 0 then
    v_hour := extract(hour from v_start);
    if v_hour >= v_night_from or v_hour < v_night_to then
      return 'nuit';
    end if;
    return 'aucune';
  end if;

  if v_minutes_night * 2 > v_minutes_total then
    return 'nuit';
  end if;

  return 'aucune';
end
$$;

comment on function app.trip_time_context(timestamptz, timestamptz, text, text) is
  'Majoration applicable à un trajet. Week-end et jour férié se jugent à l''heure de prise en charge (samedi dès 12 h, dimanche, férié) ; la nuit se juge à la majorité de la durée en charge. Convention-cadre du 29/07/2025, annexe 2.';
