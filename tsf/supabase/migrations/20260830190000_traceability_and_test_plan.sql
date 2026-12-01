-- =============================================================================
-- 20260830190000_traceability_and_test_plan
-- Deux lectures que le dossier de conformité réclame, et qui n'existaient pas.
-- Rollback : supabase/rollback/20260830190000_traceability_and_test_plan.sql
--
-- 1. SÉCURISATION DES DONNÉES DE FACTURATION (§ 2.7 du cahier de test)
--
-- « Pour les mises à jour de données unitaires de références suivantes, fournir
--   les explications de leur mode de gestion et les copies écran associées. »
--   Suit une liste précise, puis : « Historisation — Historique sur 27 mois —
--   Impossibilité de modifier les données historisées. »
--
-- Les VERROUS existaient déjà : `app.guard_historised_parameter()` refuse toute
-- réécriture d'un paramètre dont la date d'effet est atteinte, et l'écriture de
-- la table est réservée à `service_role`. Ce qui manquait, c'est la PREUVE À
-- L'ÉCRAN : aucune lecture ne montrait le référentiel, ses sources, ses dates
-- d'effet et son historique. On ne pouvait rien photographier.
--
-- POURQUOI RIEN N'EST PURGÉ À 27 MOIS
--
-- Le cahier exige un historique DE 27 mois : c'est une durée de rétention
-- minimale, pas une obligation d'effacer au-delà. Supprimer un paramètre ayant
-- pris effet est d'ailleurs déjà interdit par le trigger d'historisation — et
-- doit le rester, puisque ce paramètre a pu tarifer une facture transmise. La
-- fenêtre est donc un filtre de LECTURE, ouvert à 27 mois par défaut.
--
-- 2. LE PLAN DE TESTS PERSONNALISÉ
--
-- « Compléter le Plan de Tests à chaque nouveau dépôt de dossier avec les
--   informations (Numéro de facturation PS, numéro de facture, numéro de lot et
--   date de transmission). » Le classeur du CNDA ajoute une colonne :
--   « ID Fichier B2 — T0 (50-55) ».
--
-- Ces cinq valeurs vivaient dans quatre tables différentes, et l'identification
-- de fichier n'était affichée nulle part : il fallait ouvrir le fichier et
-- compter les caractères. Recopier à la main cinq colonnes pour trente et une
-- lignes, c'est se tromper.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Le référentiel tarifaire, tel qu'il doit se photographier.
--
-- Une ligne par valeur ayant existé dans la fenêtre, du plus récent au plus
-- ancien, avec sa portée, sa source et sa période d'application. `is_current`
-- distingue ce qui s'applique aujourd'hui de ce qui a été remplacé.
-- ---------------------------------------------------------------------------
create or replace function public.tariff_referential_history(
  p_months integer default 27,
  p_on     date    default current_date
)
returns table (
  parameter_key  text,
  scope          public.tariff_scope,
  scope_value    text,
  value_cents    bigint,
  value_numeric  numeric,
  source         text,
  effective_from date,
  effective_to   date,
  is_current     boolean,
  is_editable    boolean
)
language sql
stable
security invoker
set search_path = ''
as $$
  select t.parameter_key, t.scope, t.scope_value,
         t.value_cents, t.value_numeric, t.source,
         t.effective_from, t.effective_to,
         t.effective_from <= p_on and (t.effective_to is null or t.effective_to > p_on),
         -- Un paramètre dont la date d'effet n'est pas atteinte reste
         -- modifiable ; dès qu'elle l'est, il a pu tarifer une facture et
         -- devient définitif. C'est exactement ce que le trigger applique.
         t.effective_from > current_date
  from public.tariff_parameters t
  where t.effective_from >= (p_on - make_interval(months => greatest(p_months, 1)))::date
     or t.effective_to is null
     or t.effective_to > (p_on - make_interval(months => greatest(p_months, 1)))::date
  order by t.parameter_key, t.scope, t.scope_value, t.effective_from desc;
$$;

comment on function public.tariff_referential_history(integer, date) is
  'Référentiel tarifaire et son historique, 27 mois par défaut — § 2.7 du cahier de test CNDA. Lecture seule : la table n''est écrite par aucun rôle applicatif, et un paramètre ayant pris effet est définitif.';

revoke all on function public.tariff_referential_history(integer, date) from public, anon;
grant execute on function public.tariff_referential_history(integer, date)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Les données du § 2.7, groupées comme le cahier les énumère.
--
-- Le cahier ne demande pas « le barème » : il demande trois familles, chacune
-- rattachée à ce dont elle dépend. Les rendre dans cet ordre évite d'avoir à
-- expliquer, en séance, pourquoi un tarif kilométrique voisine un abattement
-- national.
-- ---------------------------------------------------------------------------
create or replace function public.secured_billing_data()
returns table (
  family        text,
  depends_on    text,
  parameter_key text,
  label         text
)
language sql
immutable
set search_path = ''
as $$
  select * from (values
    ('Données en fonction du département d''ADS de la société de taxi',
     'departement', 'tarif_km', 'Tarif kilométrique'),

    ('Données en fonction de l''organisme local d''Assurance Maladie dont dépend l''ADS',
     'organisme', 'supplement_forfaitaire_01', 'Supplément forfaitaire n° 01'),
    ('Données en fonction de l''organisme local d''Assurance Maladie dont dépend l''ADS',
     'organisme', 'supplement_forfaitaire_02', 'Supplément forfaitaire n° 02'),
    ('Données en fonction de l''organisme local d''Assurance Maladie dont dépend l''ADS',
     'organisme', 'supplement_forfaitaire_03', 'Supplément forfaitaire n° 03'),
    ('Données en fonction de l''organisme local d''Assurance Maladie dont dépend l''ADS',
     'organisme', 'seuil_trajet_seul_km', 'Seuil kilométrique de trajet seul'),

    ('Données nationales', 'national', 'forfait_fx1', 'Tarif du forfait de prise en charge'),
    ('Données nationales', 'national', 'forfait_fx2', 'Tarif du forfait Grande Ville'),
    ('Données nationales', 'national', 'forfait_distance_min_km',
     'Distance minimale couverte par le forfait'),
    ('Données nationales', 'national', 'vide_coefficient_avant_seuil',
     'Coefficient aller ou retour à vide, en deçà du seuil'),
    ('Données nationales', 'national', 'vide_coefficient_apres_seuil',
     'Coefficient aller ou retour à vide, au-delà du seuil'),
    ('Données nationales', 'national', 'vide_seuil_km',
     'Seuil n° 1 kilométrique aller ou retour à vide'),
    ('Données nationales', 'national', 'majoration_nuit',
     'Coefficient de majoration de nuit'),
    ('Données nationales', 'national', 'majoration_ferie',
     'Coefficient de majoration dimanche, jour férié et samedi après-midi'),
    ('Données nationales', 'national', 'abattement_2_patients',
     'Abattement pour 2 malades transportés'),
    ('Données nationales', 'national', 'abattement_3_patients',
     'Abattement pour 3 malades transportés'),
    ('Données nationales', 'national', 'abattement_4_patients',
     'Abattement pour 4 malades transportés et plus'),
    ('Données nationales', 'national', 'abattement_trajet_seul',
     'Abattement de trajet seul au-delà du seuil'),
    ('Données nationales', 'national', 'tarif_tpmr', 'Tarif du supplément TPMR')
  ) as t(family, depends_on, parameter_key, label);
$$;

comment on function public.secured_billing_data() is
  'Les données unitaires de référence énumérées au § 2.7 du cahier de test CNDA, avec la portée dont chacune dépend. Sert de plan à l''écran de traçabilité.';

revoke all on function public.secured_billing_data() from public, anon;
grant execute on function public.secured_billing_data() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Le plan de tests, prêt à recopier.
--
-- Une ligne par facture transmise, avec les cinq colonnes que le classeur du
-- CNDA attend. L'identification de fichier est LUE dans le fichier produit, aux
-- positions 50 à 55 du type 000 — et non reconstituée depuis le numéro de lot,
-- ce qui reviendrait à recopier une intention plutôt qu'un fait.
-- ---------------------------------------------------------------------------
create or replace function public.test_plan_rows()
returns table (
  invoice_number   text,
  batch_number     text,
  ps_number        text,
  b2_file_id       text,
  sent_at          timestamptz,
  batch_status     public.batch_status,
  return_reference text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select i.number,
         b.number,
         c.am_number,
         btrim(substring(split_part(f.content, E'\n', 1) from 50 for 6)),
         b.sent_at,
         b.status,
         coalesce((select r.reference from public.return_files r
                    where r.batch_id = b.id and r.reference <> ''
                    order by r.received_at desc limit 1), '')
  from public.transmission_batch_invoices bi
  join public.transmission_batches b on b.id = bi.batch_id
  join public.invoices i             on i.id = bi.invoice_id
  join public.companies c            on c.id = b.company_id
  left join public.transmission_files f on f.batch_id = b.id
  where b.company_id = app.current_company_id()
  order by b.sent_at nulls last, b.number, i.number;
$$;

comment on function public.test_plan_rows() is
  'Une ligne par facture transmise, aux colonnes du plan de tests personnalisé du CNDA : n° de facturation PS, n° de facture, n° de lot, ID fichier B2 (type 0 positions 50-55) et date d''envoi.';

revoke all on function public.test_plan_rows() from public, anon;
grant execute on function public.test_plan_rows() to authenticated, service_role;
