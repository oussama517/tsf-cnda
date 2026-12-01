-- =============================================================================
-- 20260830160000_amc_grande_ville_supplements
-- Trois notions que le cahier de test exige et que le schéma ne portait pas :
-- la part complémentaire, le forfait Grande Ville, les suppléments multiples.
-- Rollback : supabase/rollback/20260830160000_amc_grande_ville_supplements.sql
--
-- Migration ADDITIVE : `add column if not exists` partout. Une seule contrainte
-- est remplacée — celle du recoupement des parts — et son rollback la restitue.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. LA PART COMPLÉMENTAIRE
--
-- `b2_flow()` écrivait `v_amc := 0` en dur. Les cas 15, 15 Bis, 21 et 22 du
-- cahier concernent une bénéficiaire C2S en tiers payant AMO **et** AMC : le
-- total complémentaire du type 5 et celui du type 6 sortaient vides, alors que
-- la mutuelle règle bien le ticket modérateur.
--
-- Le recoupement devient donc ternaire : dépense = part organisme + part
-- complémentaire + part assuré. La contrainte binaire précédente aurait refusé
-- toute ligne portant une part AMC non nulle.
--
-- POURQUOI UNE COLONNE ET NON UN CALCUL À LA VOLÉE
--
-- Une facture validée est figée : ses lignes doivent rester relisibles telles
-- qu'elles ont été transmises, même si la mutuelle du bénéficiaire change
-- ensuite. Recalculer la part AMC à l'affichage ferait diverger le document du
-- flux déjà parti.
-- ---------------------------------------------------------------------------
alter table public.invoice_lines
  add column if not exists amc_cents bigint not null default 0 check (amc_cents >= 0);

alter table public.invoice_lines
  drop constraint if exists invoice_lines_parts_balance;

alter table public.invoice_lines
  add constraint invoice_lines_parts_balance
  check (base_cents = organisme_cents + amc_cents + insured_cents);

comment on column public.invoice_lines.amc_cents is
  'Part réglée par l''organisme complémentaire. Alimente total_amc du type 5 et montant_amc du type 6. Nulle hors tiers payant AMC.';

comment on constraint invoice_lines_parts_balance on public.invoice_lines is
  'Dépense réelle = part organisme + part complémentaire + part assuré. Recoupement exigé par MANDATORY_B2_INVOICE.md, garanti en centimes entiers.';

-- ---------------------------------------------------------------------------
-- 2. LE FORFAIT GRANDE VILLE
--
-- La convention-cadre du 29/07/2025 institue « un forfait "Grande ville" d'une
-- valeur de 15 € » qui s'ajoute au forfait de prise en charge — d'où les 28 €
-- du paramètre `forfait_fx2`, déjà au barème.
--
-- CE QUI DÉCLENCHE L'ÉLIGIBILITÉ RESTE UNE QUESTION OUVERTE
--
-- La convention énumère des VILLES : Marseille, Paris, Nice, Toulouse, Lyon,
-- Strasbourg, Montpellier, Rennes, Bordeaux, Lille, Grenoble, Nantes, et les
-- départements 92, 93, 94. Le cahier de test, lui, annote un ÉTABLISSEMENT :
-- au cas 23, l'hôpital FINESS 690123456 de Villeurbanne porte la mention
-- « Eligible Forfait Grande Ville » — or Villeurbanne ne figure pas dans la
-- liste de la convention.
--
-- Et la réciproque est plus troublante encore : Grenoble Y FIGURE, et les cas
-- 03, 04, 11, 17, 18, 19, 20, 21 et 22 partent de Grenoble ou y arrivent sans
-- porter aucune mention de forfait Grande Ville. Déduire l'éligibilité de la
-- commune ferait donc basculer neuf cas en FX2 contre ce qu'annonce le cahier.
--
-- L'éligibilité est donc portée par une DONNÉE explicite du trajet, et non
-- déduite d'une liste de communes. C'est le seul choix qui produise le cas 23
-- sans casser les neuf autres. La règle de déduction reste à confirmer contre
-- le cahier des charges à l'attention des éditeurs, § 2.4.1.
-- ---------------------------------------------------------------------------
alter table public.transport_jobs
  add column if not exists grande_ville_eligible boolean not null default false;

comment on column public.transport_jobs.grande_ville_eligible is
  'Le lieu de prise en charge ou de dépôt ouvre droit au forfait Grande Ville. Donnée explicite : la règle de déduction depuis la commune reste à confirmer (CDC éditeurs § 2.4.1).';

-- ---------------------------------------------------------------------------
-- 3. LES SUPPLÉMENTS FORFAITAIRES MULTIPLES
--
-- Les cas 11, 13, 14 et 16 portent « N° SUPPLEMENT FORFAITAIRE 01 - 03 » : deux
-- suppléments sur un même trajet. `local_supplement_code` n'en tient qu'un, et
-- le second était perdu — pas seulement à l'écriture du flux, mais dès le
-- calcul du montant.
--
-- POURQUOI UN TABLEAU EN PARALLÈLE, ET NON UN REMPLACEMENT
--
-- La colonne scalaire est lue par six fonctions SQL et deux structures Swift.
-- La remplacer d'un bloc dépasserait de loin ce que ce correctif doit porter.
-- Le tableau devient la source de vérité du moteur ; la colonne scalaire est
-- CONSERVÉE et reste alimentée pour l'existant, le tableau étant initialisé
-- depuis elle. Les deux ne peuvent pas diverger : une contrainte l'interdit.
-- ---------------------------------------------------------------------------
alter table public.transport_jobs
  add column if not exists local_supplement_codes text[] not null default '{}';

-- Initialisation depuis la valeur scalaire existante.
update public.transport_jobs
   set local_supplement_codes = array[local_supplement_code]
 where local_supplement_code is not null
   and local_supplement_codes = '{}';

-- Une contrainte CHECK n'admet pas de sous-requête, et PostgreSQL n'offre pas
-- de « array_distinct ». Le dédoublonnage passe donc par une fonction, marquée
-- IMMUTABLE parce qu'elle ne lit rien d'autre que son argument — condition pour
-- qu'une contrainte puisse l'appeler sans devenir fausse après coup.
create or replace function app.array_is_set(p_values text[])
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_values is null
      or cardinality(p_values) = (select count(distinct x) from unnest(p_values) x);
$$;

comment on function app.array_is_set(text[]) is
  'Vrai quand le tableau ne contient aucun doublon. Écrite pour les contraintes, où une sous-requête est interdite.';

do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'transport_jobs_local_supplement_codes_shape') then
    alter table public.transport_jobs
      add constraint transport_jobs_local_supplement_codes_shape
      check (
        -- Les seuls numéros que le mémento publie, par caisse d'ADS.
        local_supplement_codes <@ array['01', '02', '03']
        -- Un même supplément ne se facture pas deux fois sur un trajet.
        and app.array_is_set(local_supplement_codes)
      );
  end if;

  -- Le scalaire, quand il est renseigné, doit figurer dans le tableau. C'est ce
  -- qui interdit aux deux représentations de raconter deux histoires.
  if not exists (select 1 from pg_constraint
                 where conname = 'transport_jobs_local_supplement_codes_agree') then
    alter table public.transport_jobs
      add constraint transport_jobs_local_supplement_codes_agree
      check (
        local_supplement_code is null
        or local_supplement_code = any (local_supplement_codes)
      );
  end if;
end
$$;

comment on column public.transport_jobs.local_supplement_codes is
  'Tous les suppléments forfaitaires du trajet. Source de vérité du moteur tarifaire ; `local_supplement_code` n''en garde que le premier, pour l''existant.';

-- Réconciliation des deux représentations.
--
-- Six fonctions SQL et deux structures Swift écrivent encore la colonne
-- scalaire sans rien savoir du tableau. Sans ce trigger, chacune de leurs
-- écritures violerait la contrainte d'accord ci-dessus — ce qui reviendrait à
-- imposer la migration de tous les appelants d'un coup.
--
-- La règle est déterministe et se lit en une phrase : CELUI QUI VIENT D'ÊTRE
-- ÉCRIT FAIT FOI. Écrire le tableau recale le scalaire sur son plus petit
-- élément ; écrire le scalaire remplace le tableau. Aucune écriture n'est
-- silencieusement perdue, et les deux ne peuvent pas raconter deux histoires.
create or replace function app.sync_local_supplements()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if coalesce(array_length(new.local_supplement_codes, 1), 0) > 0 then
      new.local_supplement_code :=
        (select min(c) from unnest(new.local_supplement_codes) c);
    elsif new.local_supplement_code is not null then
      new.local_supplement_codes := array[new.local_supplement_code];
    end if;
    return new;
  end if;

  if new.local_supplement_codes is distinct from old.local_supplement_codes then
    new.local_supplement_code :=
      (select min(c) from unnest(new.local_supplement_codes) c);
  elsif new.local_supplement_code is distinct from old.local_supplement_code then
    new.local_supplement_codes :=
      case when new.local_supplement_code is null then '{}'::text[]
           else array[new.local_supplement_code] end;
  end if;

  return new;
end
$$;

comment on function app.sync_local_supplements() is
  'Tient accordés `local_supplement_code` et `local_supplement_codes` : la dernière des deux colonnes écrite fait foi.';

drop trigger if exists transport_jobs_sync_local_supplements on public.transport_jobs;
create trigger transport_jobs_sync_local_supplements
  before insert or update of local_supplement_code, local_supplement_codes
  on public.transport_jobs
  for each row execute function app.sync_local_supplements();

-- ---------------------------------------------------------------------------
-- 4. LA DATE DE MATERNITÉ
--
-- Le cas 16 porte « Nature d'assurance : Maternité — Date de maternité (DPG) :
-- 01/02/2025 ». La nature d'assurance existait déjà sur le bénéficiaire ; la
-- date présumée de grossesse n'avait nulle part où aller.
--
-- Elle vit sur la PRESCRIPTION et non sur le bénéficiaire : c'est une donnée
-- d'épisode de soins, qui change d'une grossesse à l'autre et n'a pas à
-- survivre dans la fiche patiente une fois l'épisode clos.
-- ---------------------------------------------------------------------------
alter table public.prescriptions
  add column if not exists maternity_date date;

comment on column public.prescriptions.maternity_date is
  'Date présumée de grossesse (DPG). Exigée par le cas 16 du cahier de test CNDA lorsque la nature d''assurance est la maternité.';
