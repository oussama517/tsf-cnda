-- =============================================================================
-- 20260903200000_sefi_module
-- Le socle SEFi, à côté du B2 — jamais dedans.
-- Rollback : supabase/rollback/20260903200000_sefi_module.sql
--
-- CE QUE CE LOT NE FAIT PAS
--
-- Il ne touche à AUCUNE table existante. Pas une colonne ajoutée à `companies`,
-- `invoices`, `transport_jobs` ou `transmission_batches` ; pas un `create or
-- replace` sur une fonction du moteur B2 ; pas un trigger modifié. Le drapeau
-- d'activation vit dans une table neuve, `sefi_settings`, précisément pour que
-- le B2 n'ait pas à connaître son existence.
--
-- Les clés étrangères vers les tables du B2 sont toutes en `cascade` ou en
-- `set null`, jamais en `restrict` : une contrainte `restrict` posée ici
-- refuserait une suppression que le B2 accepte aujourd'hui, et ce serait une
-- modification de son comportement.
--
-- CE QU'IL FAIT
--
-- Il pose ce que le package SEFi Taxi DRAFT permet de poser sans rien deviner :
-- le paramétrage, le registre des opérations avec leur état réel, le journal
-- des échanges, et la couche pièces justificatives réduite à son modèle de
-- données. Tout est derrière `sefi.actif()`, qui vaut FAUX tant que personne
-- n'a explicitement activé la voie.
--
-- LE PRINCIPE
--
-- Une opération que le DRAFT ne décrit pas assez n'est pas écrite. Elle est
-- DÉCLARÉE, avec le motif du blocage, dans `sefi_operations`. C'est le même
-- parti que `certificate_check_rules` et `return_parsers` : une case vide qui
-- se nomme vaut mieux qu'une implémentation devinée.
--
-- Sources : FACT-SFG-030 v05.47, 031 v03.17, 032 v03.57, 033 v03.20, 034
-- v03.17, 035 v03.44, 060 v03.36 ; SEL-MP-012 v02.19, 014 v03.16, 015 v03.50,
-- 016 v03.39 ; PDT-INF-934 du 10/07/2026 ; PDT-INF-293 v3.04 du 09/07/2026.
-- Tous ces documents sont à l'état PROVISOIRE.
-- =============================================================================

create schema if not exists sefi;
comment on schema sefi is
  'Fonctions internes de la voie SEFi. Le pendant de `app` pour le B2, et sans aucun appel de l''un vers l''autre.';

revoke all on schema sefi from public;
grant usage on schema sefi to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Types propres à SEFi.
--
-- Ils ne réutilisent aucun enum du B2. `invoice_status` et `batch_status`
-- gardent exactement leurs valeurs : les renommer ou les étendre casserait le
-- frontend B2, et le cycle de vie d'une FEL n'est de toute façon pas celui
-- d'une facture B2 (FACT-SFG-030 § 2.4.1, figures 2 et 3).
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_type where typname = 'sefi_technical_status') then
    create type public.sefi_technical_status as enum (
      'en_attente',       -- appel émis, réponse pas encore reçue
      'succes',           -- réponse HTTP/SOAP exploitable
      'erreur_technique', -- Fault SOAP, siram_*/desir_*
      'erreur_transport', -- réseau, TLS, DNS
      'timeout'
    );
  end if;

  if not exists (select 1 from pg_type where typname = 'sefi_functional_status') then
    create type public.sefi_functional_status as enum (
      'sans_objet',    -- l'opération ne rend pas de verdict fonctionnel
      'en_attente',
      'recevable',     -- WS_FT2 : clause ET certificat renseignés
      'non_recevable', -- WS_FT2 : ni clause ni certificat (CE2 de FTE02.03)
      'valide',        -- WS_FT3 : accusé de réception reçu
      'refuse'         -- diagnostic bloquant
    );
  end if;

  if not exists (select 1 from pg_type where typname = 'sefi_error_severity') then
    -- Les quatre valeurs de `severiteeEnum`, schema_faultSOAP_V01_01.xsd.
    create type public.sefi_error_severity as enum (
      'information', 'avertissement', 'erreur', 'fatale'
    );
  end if;

  if not exists (select 1 from pg_type where typname = 'sefi_pj_lot_status') then
    -- FACT-SFG-033 § 2.2 et § 2.4.1.4.2.
    create type public.sefi_pj_lot_status as enum (
      'non_emis', 'a_transmettre', 'emis', 'archive', 'collecte_papier'
    );
  end if;

  if not exists (select 1 from pg_type where typname = 'sefi_pj_document_status') then
    create type public.sefi_pj_document_status as enum (
      'a_finaliser', 'finalise', 'emis_amo'
    );
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- Les points d'accès aux téléservices.
--
-- CITÉS, pas inventés : SEL-MP-015 § 3.3.1 et § 3.3.2 les impriment, et les
-- quatre autres guides d'intégration donnent les mêmes. `confirmed` reste FAUX
-- tant qu'un appel réel n'a pas abouti — exactement comme pour l'annuaire du
-- GIE.
-- ---------------------------------------------------------------------------
create table if not exists public.sefi_endpoints (
  environment        text primary key check (environment in ('test', 'production')),
  url                text not null check (btrim(url) <> ''),
  authorization_type text not null check (btrim(authorization_type) <> ''),
  source             text not null check (btrim(source) <> ''),
  confirmed          boolean not null default false
);

alter table public.sefi_endpoints enable row level security;
revoke all on public.sefi_endpoints from public, anon, authenticated;
grant select on public.sefi_endpoints to authenticated;
grant all on public.sefi_endpoints to service_role;

drop policy if exists sefi_endpoints_read on public.sefi_endpoints;
create policy sefi_endpoints_read on public.sefi_endpoints
  for select to authenticated using (true);

insert into public.sefi_endpoints (environment, url, authorization_type, source)
values
  ('test',       'https://qualiflps.services-ps.ameli.fr/lps', '4',
   'SEL-MP-015 v03.50 § 3.3.1 (identique dans SEL-MP-012, 014, 016)'),
  ('production', 'https://services-ps.ameli.fr/lps',           '4',
   'SEL-MP-015 v03.50 § 3.3.2 (identique dans SEL-MP-012, 014, 016)')
on conflict (environment) do update set
  url = excluded.url,
  authorization_type = excluded.authorization_type,
  source = excluded.source;

comment on table public.sefi_endpoints is
  'Adresses des téléservices SEFi, citées des guides d''intégration. `confirmed` ne passe à vrai qu''après un appel réel abouti : tant qu''il est faux, l''adresse est documentée mais non éprouvée.';

-- ---------------------------------------------------------------------------
-- Le registre des opérations SEFi.
--
-- C'est le cœur honnête du lot : il dit, pour chaque opération, si le contrat
-- est dans le package, si elle est obligatoire, et pourquoi elle n'est pas
-- implémentée quand elle ne l'est pas. Aucune ligne n'est marquée implémentée
-- sans que le code correspondant existe.
-- ---------------------------------------------------------------------------
create table if not exists public.sefi_operations (
  code             text primary key check (code ~ '^[A-Z0-9_]{3,20}$'),
  label            text    not null check (btrim(label) <> ''),
  contract         text    not null default '',
  wsdl_operation   text    not null default '',
  mandatory        boolean not null,
  activation_field text    not null default '',
  contract_present boolean not null,
  implemented      boolean not null default false,
  blocking_reason  text    not null default '',
  source           text    not null check (btrim(source) <> ''),
  constraint sefi_operations_reason_when_unimplemented
    check (implemented or btrim(blocking_reason) <> '')
);

alter table public.sefi_operations enable row level security;
revoke all on public.sefi_operations from public, anon, authenticated;
grant select on public.sefi_operations to authenticated;
grant all on public.sefi_operations to service_role;

drop policy if exists sefi_operations_read on public.sefi_operations;
create policy sefi_operations_read on public.sefi_operations
  for select to authenticated using (true);

insert into public.sefi_operations
  (code, label, contract, wsdl_operation, mandatory, activation_field,
   contract_present, implemented, blocking_reason, source)
values
  ('WS_FT2', 'Vérifier la recevabilité d''une FEL',
   'ServiceAccueilSEFiTransport_EXP_2.0.0', 'controlerRecevabilite',
   true, '', true, false,
   'Message et lecture de réponse écrits et éprouvés hors ligne ; l''appel réel attend l''assertion PS, qui exige la carte CPx (SEL-MP-015 § 3.1).',
   'FACT-SFG-032 § 2.3.3 ; SEL-MP-015 § 2.1'),

  ('WS_FT3', 'Valider une FEL',
   'ServiceAccueilSEFiTransport_EXP_2.0.0', 'valider',
   true, '', true, false,
   'Idem WS_FT2 : le message est construit, l''appel réel attend l''assertion PS.',
   'FACT-SFG-032 § 2.3.4 ; SEL-MP-015 § 2.2'),

  ('WS_FT1', 'Consulter une FEL',
   'SEMaFELTransport_EXP_1.1.0', 'consulter',
   false, '', true, false,
   'Aucune règle de gestion du corpus n''appelle cette opération : son usage attendu est inconnu (question Q6 au GIE).',
   'SEL-MP-015 § 1.1.1 ; WSDL SEMaFELTransport 1.1.0'),

  ('WS_FT4', 'Déterminer les montants d''une prestation de transport',
   'SEMaFELTransport_EXP_1.1.0', 'calculerMontantsPrestation',
   false, 'EF_FTE90_54', true, false,
   'Utilisable uniquement en tarification majorée ; TSF applique la tarification socle, où RG_FTE590 impose de DÉSACTIVER ce service. Les conditions de la tarification majorée sont dans PDT-INF-818, absent du package.',
   'FACT-SFG-035 § 2.3.2 RG_FTE590 ; SEL-MP-015 § 1.1.1'),

  ('WS_PEC1', 'Acquérir les modalités de prise en charge d''une prestation',
   'ServicePEC_EXP_1.0.4', 'calculer',
   false, 'EF_FTE90_29', true, false,
   'Contrat présent et structure de réponse posée ; l''appel réel attend l''assertion PS.',
   'FACT-SFG-032 RG_FTE203 ; SEL-MP-016 ; WSDL ServicePEC 1.0.4'),

  ('WS_PL1', 'Acquérir les informations d''une prescription en ligne',
   'PELTranspLPS_EXP_2.2.1', 'acquerirPrescription',
   false, '', true, false,
   'Obligatoire en scénario PEL seulement. Hors périmètre de cette passe : TSF facture aujourd''hui sur prescription papier.',
   'FACT-SFG-031 § 2.3 ; FACT-SFG-034 § 2.3.3'),

  ('WS_PL2', 'Réserver des prestations d''une PEL',
   'PELTranspLPS_EXP_2.2.1', 'reserverTrajet',
   false, '', true, false,
   'Idem WS_PL1 : scénario PEL uniquement, hors périmètre de cette passe.',
   'FACT-SFG-031 § 2.3.1'),

  ('WS_PL3', 'Signaler la réalisation de prestations d''une PEL',
   'PELTranspLPS_EXP_2.2.1', 'executerTrajet',
   false, '', true, false,
   'Idem WS_PL1 : scénario PEL uniquement, hors périmètre de cette passe.',
   'FACT-SFG-031 § 2.3.2'),

  ('WS_PS1', 'Acquérir les informations d''un PS par n° AM',
   'InfoPS_EXP_2.0.6', 'rechercherPrescripteurPraticien',
   false, 'EF_FTE90_11', true, false,
   'Contrat présent ; l''appel réel attend l''assertion PS.',
   'FACT-SFG-035 § 2.3.2 RG_FTE581 ; FACT-SFG-034 § 2.3.1.1'),

  ('WS_PS3', 'Acquérir les informations d''un établissement par n° FINESS',
   'InfoPS_EXP_2.0.6', 'rechercherEtablissement',
   false, 'EF_FTE90_13', true, false,
   'Contrat présent ; l''appel réel attend l''assertion PS.',
   'FACT-SFG-035 § 2.3.2 RG_FTE583 ; FACT-SFG-034 § 2.3.1.2'),

  ('WS_PS4', 'Acquérir les informations RNT du transporteur',
   'InfoPS_EXP_2.0.6', 'rechercherDonneesTransporteur',
   false, 'EF_FTE90_14', true, false,
   'Contrat présent ; l''appel réel attend l''assertion PS.',
   'FACT-SFG-035 § 2.3.2 RG_FTE584 ; FACT-SFG-034 § 2.3.1.3'),

  ('WS_BS1', 'Identifier un bénéficiaire',
   '', '',
   false, 'EF_FTE90_21', false, false,
   'CONTRAT ABSENT du package : il est livré séparément dans le « Package TLSi service transverse bénéficiaire », sur l''espace Industriels (PDT-INF-934 p. 3). Sans WSDL ni XSD, aucun message ne peut être écrit.',
   'FACT-SFG-035 § 2.3.2 RG_FTE585 ; PDT-INF-934 p. 3'),

  ('WS_BS2', 'Acquérir les données d''un bénéficiaire',
   '', '',
   false, 'EF_FTE90_22', false, false,
   'CONTRAT ABSENT du package, même motif que WS_BS1. Seule la structure des données attendues est posée, d''après FACT-SFG-032 RG_FTE202 et FACT-SFG-035 RG_FTE586.',
   'FACT-SFG-035 § 2.3.2 RG_FTE586 ; PDT-INF-934 p. 3'),

  ('SCOR', 'Transmettre les pièces justificatives',
   '', '',
   true, '', false, false,
   'SPÉCIFICATIONS ABSENTES : FACT-SFG-033 § 1.4 annonce que les SFG SCOR (PG, TT-TA, DICO) sont fournies aux éditeurs, mais elles ne sont pas dans le package. Le format SCANORDO, la structure du lot et le message SEH sont donc hors de portée. Seul le modèle de données de FACT-SFG-033 § 2.4.1.1 est posé.',
   'FACT-SFG-033 § 1.4, § 2.4.1.1 à § 2.4.1.4')
on conflict (code) do update set
  label = excluded.label, contract = excluded.contract,
  wsdl_operation = excluded.wsdl_operation, mandatory = excluded.mandatory,
  activation_field = excluded.activation_field,
  contract_present = excluded.contract_present,
  implemented = excluded.implemented,
  blocking_reason = excluded.blocking_reason, source = excluded.source;

comment on table public.sefi_operations is
  'Registre des opérations SEFi : contrat présent ou non, obligatoire ou non, implémentée ou non, et le motif quand elle ne l''est pas. Aucune ligne n''est marquée implémentée sans code correspondant.';

-- ---------------------------------------------------------------------------
-- Le paramétrage par société — et le drapeau.
--
-- Une table à part, et non une colonne sur `companies` : ajouter une colonne à
-- `companies` serait modifier une table que le B2 emploie, ce qui est
-- précisément ce qu'on s'interdit. L'absence de ligne vaut « désactivé ».
--
-- `on delete cascade` vers `companies` : la suppression d'une société continue
-- de se comporter exactement comme avant ce lot.
-- ---------------------------------------------------------------------------
create table if not exists public.sefi_settings (
  company_id  uuid primary key references public.companies (id) on delete cascade,

  -- Le drapeau. FAUX par défaut, et il n'existe aucun chemin qui le passe à
  -- vrai tout seul.
  enabled     boolean not null default false,

  environment text not null default 'test'
    references public.sefi_endpoints (environment) on update cascade,

  -- Numéro d'autorisation délivré par le CNDA, type « 4 » (SEL-MP-015 § 3.3).
  -- Vide = non délivré. Distinct du numéro d'agrément B2 du type 6.
  authorization_number text not null default '',

  -- FTE05.01 — RG_FTE501 à RG_FTE504.
  emitter_id       text not null default '',   -- EF_FTE91_01
  emitter_email    text not null default '',   -- EF_FTE91_02
  billing_ps_id    text not null default '',   -- EF_FTE91_03
  billing_ps_name  text not null default '',   -- EF_FTE91_04
  ads_number       text not null default '',   -- RG_FTE502, spécifique taxi
  conventional_option boolean not null default false, -- EF_FTE91_05

  -- FTE05.02 — indicateurs d'activation. « Par défaut l'appel à ce service
  -- doit être activé », sauf WS_FT4 : RG_FTE590 impose de le désactiver en
  -- tarification socle, qui est celle que TSF applique.
  ws_ps1_enabled  boolean not null default true,   -- EF_FTE90_11
  ws_ps3_enabled  boolean not null default true,   -- EF_FTE90_13
  ws_ps4_enabled  boolean not null default true,   -- EF_FTE90_14
  ws_bs1_enabled  boolean not null default true,   -- EF_FTE90_21
  ws_bs2_enabled  boolean not null default true,   -- EF_FTE90_22
  ws_pec1_enabled boolean not null default true,   -- EF_FTE90_29
  ws_ft4_enabled  boolean not null default false,  -- EF_FTE90_54

  -- FTE05.03 — RG_FTE592 et RG_FTE593.
  max_trips_per_fel  smallint not null default 36,  -- EF_FTE92_10
  pj_max_delay_hours smallint not null default 48,  -- EF_FTE92_11
  tp_amo_default     boolean  not null default true, -- EF_FTE92_12

  -- FTE05.05 — historisation des échanges, activable service par service.
  log_ws_ft2 boolean not null default true,
  log_ws_ft3 boolean not null default true,
  exchange_retention_months smallint not null default 27,

  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),

  constraint sefi_settings_authorization_shape
    check (authorization_number = '' or authorization_number ~ '^[A-Za-z0-9._-]{1,32}$'),
  constraint sefi_settings_email_shape
    check (emitter_email = '' or emitter_email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  constraint sefi_settings_limits
    check (max_trips_per_fel between 1 and 36
           and pj_max_delay_hours between 1 and 720
           and exchange_retention_months between 12 and 120)
);

alter table public.sefi_settings enable row level security;
revoke all on public.sefi_settings from public, anon, authenticated;
grant select on public.sefi_settings to authenticated;
grant all on public.sefi_settings to service_role;

drop policy if exists sefi_settings_read_own on public.sefi_settings;
create policy sefi_settings_read_own on public.sefi_settings
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.sefi_settings is
  'Paramétrage SEFi par société, FTE05. `enabled` est le drapeau : faux par défaut, et l''absence de ligne vaut désactivé. Table séparée de `companies` pour que le B2 n''ait rien à connaître de SEFi.';

comment on column public.sefi_settings.exchange_retention_months is
  'Durée de conservation des requêtes et réponses. FACT-SFG-035 § 2.3.5 et FACT-SFG-030 § 2.3 écrivent DOUZE mois pour WS_FT2 et WS_FT3 ; les VINGT-SEPT mois sont la durée que CDC B2 TX attache à l''historique des données unitaires de référence (RG_FTE598). La valeur par défaut retient la plus longue des deux : conserver au-delà du plancher documenté ne viole aucune règle, l''inverse si.';

comment on column public.sefi_settings.ws_ft4_enabled is
  'Faux par défaut : RG_FTE590 impose de désactiver WS_FT4 en tarification socle, qui est celle que TSF applique avec son moteur à cinq compartiments.';

-- Les plages de numéros de lot, FTE05.03 RG_FTE591. Table plutôt que colonnes :
-- « l'Assurance Maladie pourra être amenée à modifier ces plages dans le
-- temps », et une plage périmée doit rester lisible avec sa date d'effet.
create table if not exists public.sefi_lot_ranges (
  company_id     uuid    not null references public.companies (id) on delete cascade,
  slot           smallint not null check (slot between 1 and 4),
  range_min      smallint not null check (range_min between 1 and 999),
  range_max      smallint not null check (range_max between 1 and 999),
  effective_from date    not null,
  source         text    not null check (btrim(source) <> ''),
  primary key (company_id, slot, effective_from),
  constraint sefi_lot_ranges_ordered check (range_min <= range_max)
);

alter table public.sefi_lot_ranges enable row level security;
revoke all on public.sefi_lot_ranges from public, anon, authenticated;
grant select on public.sefi_lot_ranges to authenticated;
grant all on public.sefi_lot_ranges to service_role;

drop policy if exists sefi_lot_ranges_read_own on public.sefi_lot_ranges;
create policy sefi_lot_ranges_read_own on public.sefi_lot_ranges
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.sefi_lot_ranges is
  'Plages de numéros de lot FEL, RG_FTE591. Elles NE sont PAS appliquées aux lots B2 : la question de savoir si un logiciel B2 seul doit s''y conformer est posée au GIE (Q2 de QUESTIONS_GIE_SEFI.md) et rien ne bouge côté B2 avant sa réponse écrite.';

-- ---------------------------------------------------------------------------
-- Le journal des échanges.
--
-- Une ligne par appel. Append-only : la requête et la réponse brutes sont des
-- pièces, pas des variables. Seule la complétion de la réponse est autorisée,
-- et une seule fois — c'est ce que garde le trigger plus bas.
--
-- `invoice_id` est en `set null` : le journal survit à la disparition d'une
-- facture, et surtout aucune suppression que le B2 accepte aujourd'hui n'est
-- refusée demain à cause de SEFi.
-- ---------------------------------------------------------------------------
create table if not exists public.sefi_exchanges (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,

  operation_code    text not null references public.sefi_operations (code),
  -- Identifiant d'opération SEFi : l'`Id` porté par le contexte du message.
  operation_id      text not null check (btrim(operation_id) <> ''),

  called_at         timestamptz not null default clock_timestamp(),
  responded_at      timestamptz,

  request_raw       text not null,
  response_raw      text,

  functional_status public.sefi_functional_status not null default 'en_attente',
  technical_status  public.sefi_technical_status  not null default 'en_attente',

  error_code        text not null default '',
  error_message     text not null default '',
  error_severity    public.sefi_error_severity,

  invoice_id        uuid,

  -- FACT-SFG-032 § 2.3.4 CE2 : sur `siram_40 - desir_1020`, la même FEL est
  -- représentée sans changer le numéro de facture ni le numéro de lot. Les deux
  -- appels portent le même `operation_id` et se distinguent par leur rang.
  attempt           smallint not null default 1 check (attempt between 1 and 2),

  retain_until      date not null,

  environment       text not null default 'test' check (environment in ('test', 'production')),

  constraint sefi_exchanges_response_pairs
    check ((responded_at is null) = (response_raw is null)),
  constraint sefi_exchanges_error_needs_code
    check (error_message = '' or btrim(error_code) <> ''),
  -- `set null` avec LISTE DE COLONNES : sans elle, PostgreSQL annulerait TOUTES
  -- les colonnes de la clé — `company_id` compris, qui est NOT NULL — et la
  -- suppression d'une facture échouerait. Ce serait exactement le changement de
  -- comportement du B2 qu'on s'interdit.
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete set null (invoice_id)
);

create index if not exists sefi_exchanges_company_idx
  on public.sefi_exchanges (company_id, called_at desc);
create index if not exists sefi_exchanges_operation_idx
  on public.sefi_exchanges (company_id, operation_id, attempt);
create index if not exists sefi_exchanges_invoice_idx
  on public.sefi_exchanges (invoice_id) where invoice_id is not null;
create index if not exists sefi_exchanges_retention_idx
  on public.sefi_exchanges (retain_until);

alter table public.sefi_exchanges enable row level security;
revoke all on public.sefi_exchanges from public, anon, authenticated;
grant select on public.sefi_exchanges to authenticated;
grant all on public.sefi_exchanges to service_role;

drop policy if exists sefi_exchanges_read_own on public.sefi_exchanges;
create policy sefi_exchanges_read_own on public.sefi_exchanges
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.sefi_exchanges is
  'Journal des appels SEFi : identifiant d''opération, horodatage, requête et réponse brutes, statut fonctionnel, statut technique, code et message d''erreur, facture et société liées. Append-only, avec une seule complétion possible pour la réponse.';

create or replace function sefi.exchanges_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    -- La purge légitime passe par `sefi_purger_echanges()`, qui vérifie la
    -- date de rétention. Une suppression directe est refusée.
    if current_setting('sefi.purge', true) = 'on'
       and old.retain_until < current_date then
      return old;
    end if;
    raise exception 'Un échange SEFi ne se supprime pas avant sa date de rétention (%).', old.retain_until
      using errcode = '42501', hint = 'sefi_exchange_immutable';
  end if;

  -- Seule la réponse peut être complétée, et seulement si elle était absente.
  if old.response_raw is not null then
    raise exception 'La réponse de l''échange % est déjà consignée.', old.id
      using errcode = '42501', hint = 'sefi_exchange_immutable';
  end if;

  if new.id <> old.id
     or new.company_id    <> old.company_id
     or new.operation_code <> old.operation_code
     or new.operation_id  <> old.operation_id
     or new.called_at     <> old.called_at
     or new.request_raw   <> old.request_raw
     or new.attempt       <> old.attempt
     or new.environment   <> old.environment then
    raise exception 'Seule la réponse d''un échange SEFi peut être complétée.'
      using errcode = '42501', hint = 'sefi_exchange_immutable';
  end if;

  return new;
end
$$;

drop trigger if exists sefi_exchanges_immutable on public.sefi_exchanges;
create trigger sefi_exchanges_immutable
  before update or delete on public.sefi_exchanges
  for each row execute function sefi.exchanges_append_only();

-- ---------------------------------------------------------------------------
-- Les pièces justificatives — modèle de données seulement.
--
-- FACT-SFG-033 § 2.4.1.1 spécifie entièrement CE QU'IL FAUT CONSERVER. Il ne
-- spécifie pas COMMENT l'émettre : le format SCANORDO, la structure du dossier
-- et du lot, et le message SEH vivent dans les SFG SCOR, absentes du package.
-- On pose donc le modèle, et rien de plus.
-- ---------------------------------------------------------------------------
create table if not exists public.sefi_pj_natures (
  code    text primary key check (code ~ '^[A-Z0-9]{3,6}$'),
  label   text    not null check (btrim(label) <> ''),
  for_fel boolean not null,
  for_b2  boolean not null,
  source  text    not null check (btrim(source) <> '')
);

alter table public.sefi_pj_natures enable row level security;
revoke all on public.sefi_pj_natures from public, anon, authenticated;
grant select on public.sefi_pj_natures to authenticated;
grant all on public.sefi_pj_natures to service_role;

drop policy if exists sefi_pj_natures_read on public.sefi_pj_natures;
create policy sefi_pj_natures_read on public.sefi_pj_natures
  for select to authenticated using (true);

insert into public.sefi_pj_natures (code, label, for_fel, for_b2, source) values
  ('PRST',  'Prescription de transport',                              true,  true,  'FACT-SFG-033 § 2.3'),
  ('DAPA',  'Demande d''accord préalable, volet 3',                   true,  true,  'FACT-SFG-033 § 2.3'),
  ('ANST',  'Attestation de service fait, signature manuscrite',      true,  true,  'FACT-SFG-033 § 2.3'),
  ('ASF',   'Attestation de service fait, signature numérique',       true,  true,  'FACT-SFG-033 § 2.3'),
  ('FSNC',  'Facture papier S3601',                                   false, true,  'FACT-SFG-033 § 2.3'),
  ('XFAM',  'Formulaire 606b, signature manuscrite',                  true,  true,  'FACT-SFG-033 § 2.3'),
  ('XAAM',  'Formulaire 606b annexe, signature manuscrite',           true,  true,  'FACT-SFG-033 § 2.3'),
  ('XFAN',  'Formulaire 606b, signature numérique',                   true,  true,  'FACT-SFG-033 § 2.3'),
  ('XAAN',  'Formulaire 606b annexe, signature numérique',            true,  true,  'FACT-SFG-033 § 2.3'),
  ('FRST',  'Attestation de frais de transport, péages compris',      true,  true,  'FACT-SFG-033 § 2.3'),
  ('AUTP',  'Autre pièce justificative réglementaire',                true,  true,  'FACT-SFG-033 § 2.3')
on conflict (code) do update set
  label = excluded.label, for_fel = excluded.for_fel,
  for_b2 = excluded.for_b2, source = excluded.source;

comment on table public.sefi_pj_natures is
  'Les onze natures de pièce justificative de FACT-SFG-033 § 2.3. Seul le « volet destiné à l''organisme de paiement » du 606b est transmis (notes (3) du tableau).';

-- EF_FTE84 — niveau lot de factures électroniques.
create table if not exists public.sefi_pj_lots (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete cascade,

  lot_number    text not null check (btrim(lot_number) <> ''),  -- EF_FTE84_01
  created_on    date not null,                                   -- EF_FTE84_02
  invoice_count smallint not null check (invoice_count between 0 and 999), -- EF_FTE84_03
  emitter_name  text not null default '',                        -- EF_FTE84_04
  status        public.sefi_pj_lot_status not null default 'non_emis', -- EF_FTE84_05

  -- « Type de lot de FSE » : 1 pour un lot de FEL, 2 pour un lot B2
  -- (FACT-SFG-033 § 2.4.1.3).
  fe_kind       text not null check (fe_kind in ('fel', 'b2')),

  -- Rattachement facultatif au lot B2 correspondant, en LECTURE seule.
  -- `set null` : la vie d'un lot B2 n'est jamais contrainte par SEFi.
  batch_id      uuid,

  created_at    timestamptz not null default clock_timestamp(),
  unique (company_id, lot_number, fe_kind),
  -- Nécessaire à la clé étrangère composite de `sefi_pj_documents`, déclarée
  -- ici et non après coup : une contrainte référencée doit exister avant.
  unique (id, company_id),
  foreign key (batch_id, company_id)
    references public.transmission_batches (id, company_id) on delete set null (batch_id)
);

create index if not exists sefi_pj_lots_company_idx
  on public.sefi_pj_lots (company_id, created_on desc);

alter table public.sefi_pj_lots enable row level security;
revoke all on public.sefi_pj_lots from public, anon, authenticated;
grant select on public.sefi_pj_lots to authenticated;
grant all on public.sefi_pj_lots to service_role;

drop policy if exists sefi_pj_lots_read_own on public.sefi_pj_lots;
create policy sefi_pj_lots_read_own on public.sefi_pj_lots
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.sefi_pj_lots is
  'Lot de pièces justificatives, EF_FTE84. Le rattachement à un lot B2 est facultatif et en `on delete set null` : SEFi n''empêche jamais une opération B2.';

-- EF_FTE86 — le fichier PDF de justificatif.
create table if not exists public.sefi_pj_documents (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  lot_id         uuid,
  nature_code    text not null references public.sefi_pj_natures (code),  -- EF_FTE86_04

  invoice_id     uuid,
  storage_path   text not null default '',
  sha256         text not null default '' check (sha256 = '' or sha256 ~ '^[0-9a-f]{64}$'),
  byte_size      bigint not null default 0 check (byte_size >= 0),
  constituted_on date,                                                    -- EF_FTE86_05
  status         public.sefi_pj_document_status not null default 'a_finaliser', -- EF_FTE86_06

  created_at     timestamptz not null default clock_timestamp(),
  foreign key (lot_id, company_id)
    references public.sefi_pj_lots (id, company_id) on delete set null (lot_id),
  foreign key (invoice_id, company_id)
    references public.invoices (id, company_id) on delete set null (invoice_id)
);

create index if not exists sefi_pj_documents_lot_idx
  on public.sefi_pj_documents (lot_id) where lot_id is not null;

alter table public.sefi_pj_documents enable row level security;
revoke all on public.sefi_pj_documents from public, anon, authenticated;
grant select on public.sefi_pj_documents to authenticated;
grant all on public.sefi_pj_documents to service_role;

drop policy if exists sefi_pj_documents_read_own on public.sefi_pj_documents;
create policy sefi_pj_documents_read_own on public.sefi_pj_documents
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.sefi_pj_documents is
  'Fichier PDF de justificatif, EF_FTE86. Le modèle est posé ; la mise en dossier SCANORDO et le message SEH ne le sont pas, faute des SFG SCOR.';

-- =============================================================================
-- Le drapeau, et rien ne passe à côté.
-- =============================================================================

create or replace function sefi.actif(p_company_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select s.enabled from public.sefi_settings s where s.company_id = p_company_id),
    false
  );
$$;

comment on function sefi.actif(uuid) is
  'Le seul point qui dit si la voie SEFi est ouverte pour une société. Absence de ligne = désactivé. Toute entrée du module passe par ici.';

create or replace function sefi.exiger_actif(p_company_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not sefi.actif(p_company_id) then
    raise exception 'La voie SEFi n''est pas activée pour cette société.'
      using errcode = '42501', hint = 'sefi_desactive';
  end if;
end
$$;

-- =============================================================================
-- FacturationEngine — deux voies, aucune interférence.
--
-- La voie B2 est TOUJOURS disponible. Elle ne dépend d'aucun réglage SEFi, et
-- aucune écriture dans `sefi_settings` ne peut la fermer : la fonction ci-
-- dessous ne lit même pas `sefi_settings` pour la ligne B2.
-- =============================================================================

create or replace function public.facturation_engine(p_company_id uuid default null)
returns table (
  provider  text,
  available boolean,
  reason    text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    'b2'::text,
    true,
    'Voie B2. Toujours disponible, indépendamment de tout réglage SEFi : FACT-SFG-032 RG_FTE299 en fait le mode de repli du système FTE, et PDT-INF-293 impose d''y revenir dès qu''un critère de périmètre n''est pas rempli.'::text
  union all
  select
    'sefi'::text,
    sefi.actif(coalesce(p_company_id, app.current_company_id())),
    case
      when sefi.actif(coalesce(p_company_id, app.current_company_id()))
        then 'Voie SEFi activée. Les opérations réellement exécutables restent celles marquées implémentées dans sefi_operations.'
      else 'Voie SEFi désactivée. C''est l''état par défaut : aucune ligne sefi_settings, ou enabled à faux.'
    end::text;
$$;

comment on function public.facturation_engine(uuid) is
  'Les deux voies de facturation et leur disponibilité. La ligne B2 est constante par construction : activer ou désactiver SEFi ne la lit pas, ne la calcule pas, et ne peut donc pas la changer.';

revoke all on function public.facturation_engine(uuid) from public, anon;
grant execute on function public.facturation_engine(uuid) to authenticated, service_role;

-- =============================================================================
-- Journalisation.
-- =============================================================================

create or replace function public.sefi_journaliser_appel(
  p_company_id     uuid,
  p_operation_code text,
  p_operation_id   text,
  p_request_raw    text,
  p_invoice_id     uuid default null,
  p_attempt        smallint default 1
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_settings public.sefi_settings;
  v_id       uuid;
  v_journal  boolean := true;
begin
  perform sefi.exiger_actif(p_company_id);

  if not exists (select 1 from public.sefi_operations o where o.code = p_operation_code) then
    raise exception 'Opération SEFi inconnue : %.', p_operation_code
      using errcode = '22023', hint = 'sefi_operation_inconnue';
  end if;

  select * into v_settings from public.sefi_settings s where s.company_id = p_company_id;

  -- FTE05.05 : « cette historisation doit être activable par le transporteur
  -- ou par l'éditeur pour chacun des services ».
  if p_operation_code = 'WS_FT2' then v_journal := v_settings.log_ws_ft2; end if;
  if p_operation_code = 'WS_FT3' then v_journal := v_settings.log_ws_ft3; end if;

  if not v_journal then
    return null;
  end if;

  insert into public.sefi_exchanges (
    company_id, operation_code, operation_id, request_raw,
    invoice_id, attempt, environment, retain_until
  ) values (
    p_company_id, p_operation_code, p_operation_id, p_request_raw,
    p_invoice_id, p_attempt, v_settings.environment,
    (current_date + make_interval(months => v_settings.exchange_retention_months))::date
  )
  returning id into v_id;

  return v_id;
end
$$;

comment on function public.sefi_journaliser_appel(uuid, text, text, text, uuid, smallint) is
  'Consigne un appel SEFi et rend son identifiant. Rend NULL quand l''historisation du service est désactivée (FTE05.05). Refuse quand la voie SEFi n''est pas activée.';

create or replace function public.sefi_journaliser_reponse(
  p_exchange_id       uuid,
  p_response_raw      text,
  p_technical_status  public.sefi_technical_status,
  p_functional_status public.sefi_functional_status default 'sans_objet',
  p_error_code        text default '',
  p_error_message     text default '',
  p_error_severity    public.sefi_error_severity default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid;
begin
  select e.company_id into v_company
  from public.sefi_exchanges e where e.id = p_exchange_id;

  if v_company is null then
    raise exception 'Échange SEFi introuvable : %.', p_exchange_id
      using errcode = 'P0002', hint = 'sefi_echange_introuvable';
  end if;

  perform sefi.exiger_actif(v_company);

  update public.sefi_exchanges set
    response_raw      = p_response_raw,
    responded_at      = clock_timestamp(),
    technical_status  = p_technical_status,
    functional_status = p_functional_status,
    error_code        = coalesce(p_error_code, ''),
    error_message     = coalesce(p_error_message, ''),
    error_severity    = p_error_severity
  where id = p_exchange_id;
end
$$;

comment on function public.sefi_journaliser_reponse(uuid, text, public.sefi_technical_status, public.sefi_functional_status, text, text, public.sefi_error_severity) is
  'Complète un échange avec sa réponse. Une seule fois : le trigger d''append-only refuse la seconde.';

revoke all on function public.sefi_journaliser_appel(uuid, text, text, text, uuid, smallint) from public, anon, authenticated;
grant execute on function public.sefi_journaliser_appel(uuid, text, text, text, uuid, smallint) to service_role;
revoke all on function public.sefi_journaliser_reponse(uuid, text, public.sefi_technical_status, public.sefi_functional_status, text, text, public.sefi_error_severity) from public, anon, authenticated;
grant execute on function public.sefi_journaliser_reponse(uuid, text, public.sefi_technical_status, public.sefi_functional_status, text, text, public.sefi_error_severity) to service_role;

-- ---------------------------------------------------------------------------
-- Conservation.
-- ---------------------------------------------------------------------------
create or replace function public.sefi_conservation(p_company_id uuid default null)
returns table (
  operation_code   text,
  exchange_count   bigint,
  oldest_call      timestamptz,
  newest_call      timestamptz,
  earliest_purge   date,
  retention_months smallint
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    e.operation_code,
    count(*),
    min(e.called_at),
    max(e.called_at),
    min(e.retain_until),
    max(s.exchange_retention_months)
  from public.sefi_exchanges e
  join public.sefi_settings s on s.company_id = e.company_id
  where e.company_id = coalesce(p_company_id, app.current_company_id())
  group by e.operation_code
  order by e.operation_code;
$$;

comment on function public.sefi_conservation(uuid) is
  'Ce que le journal SEFi conserve, par opération, et jusqu''à quand. Sans effet sur les journaux B2, qui ont leurs propres tables et leurs propres règles.';

revoke all on function public.sefi_conservation(uuid) from public, anon;
grant execute on function public.sefi_conservation(uuid) to authenticated, service_role;

create or replace function public.sefi_purger_echanges(p_company_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_deleted integer;
begin
  perform set_config('sefi.purge', 'on', true);
  delete from public.sefi_exchanges e
  where e.company_id = p_company_id
    and e.retain_until < current_date;
  get diagnostics v_deleted = row_count;
  perform set_config('sefi.purge', 'off', true);
  return v_deleted;
end
$$;

comment on function public.sefi_purger_echanges(uuid) is
  'Supprime les échanges dont la date de rétention est passée, et eux seuls. C''est le seul chemin de suppression : une suppression directe est refusée par le trigger.';

revoke all on function public.sefi_purger_echanges(uuid) from public, anon, authenticated;
grant execute on function public.sefi_purger_echanges(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- Supervision du délai d'envoi des PJ — FTE06.01, RG_FTE661.
--
-- Elle LIT `sefi_pj_lots`, et rien d'autre. Un lot B2 n'entre dans la
-- supervision que si quelqu'un l'y a explicitement inscrit : SEFi ne va pas
-- chercher dans les tables du B2.
-- ---------------------------------------------------------------------------
create or replace function public.sefi_pj_retards(p_company_id uuid default null)
returns table (
  lot_id     uuid,
  lot_number text,
  fe_kind    text,
  created_on date,
  age_hours  numeric,
  limit_hours smallint
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    l.id, l.lot_number, l.fe_kind, l.created_on,
    round(extract(epoch from (now() - l.created_at)) / 3600.0, 1),
    s.pj_max_delay_hours
  from public.sefi_pj_lots l
  join public.sefi_settings s on s.company_id = l.company_id
  where l.company_id = coalesce(p_company_id, app.current_company_id())
    and l.status = 'non_emis'
    and extract(epoch from (now() - l.created_at)) / 3600.0 > s.pj_max_delay_hours
  order by l.created_on;
$$;

comment on function public.sefi_pj_retards(uuid) is
  'Lots de PJ non émis au-delà du délai paramétré, RG_FTE661. Lit uniquement sefi_pj_lots : aucun lot B2 n''y figure sans inscription explicite.';

revoke all on function public.sefi_pj_retards(uuid) from public, anon;
grant execute on function public.sefi_pj_retards(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- État de préparation, à la manière de gie_campaign_readiness().
-- ---------------------------------------------------------------------------
create or replace function public.sefi_readiness(p_company_id uuid default null)
returns table (
  item   text,
  ready  boolean,
  detail text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company  uuid := coalesce(p_company_id, app.current_company_id());
  v_settings public.sefi_settings;
begin
  select * into v_settings from public.sefi_settings s where s.company_id = v_company;

  return query select
    'drapeau'::text,
    coalesce(v_settings.enabled, false),
    case when coalesce(v_settings.enabled, false)
      then 'Voie SEFi activée pour cette société.'
      else 'Voie SEFi désactivée. État par défaut, et le seul sûr tant que le corpus est PROVISOIRE.' end::text;

  return query select
    'numero_autorisation'::text,
    coalesce(btrim(v_settings.authorization_number), '') <> '',
    'Numéro d''autorisation CNDA de type « 4 », SEL-MP-015 § 3.3. Distinct du numéro d''agrément B2.'::text;

  return query select
    'identite_emetteur'::text,
    coalesce(btrim(v_settings.emitter_id), '') <> ''
      and coalesce(btrim(v_settings.billing_ps_id), '') <> '',
    'Identifiant émetteur et identifiant PS facturant, RG_FTE501 et RG_FTE503.'::text;

  return query select
    'assertion_ps'::text,
    false,
    'Non résolu : SEL-MP-015 § 3.1 exige la lecture de la carte CPx par la CryptoLib de l''ANS. Question Q4 au GIE.'::text;

  return query select
    'sfg_scor'::text,
    false,
    'Non résolu : les SFG SCOR annoncées par FACT-SFG-033 § 1.4 ne sont pas dans le package. Question Q1 au GIE.'::text;

  return query select
    'contrats_beneficiaire'::text,
    (select bool_and(o.contract_present) from public.sefi_operations o
      where o.code in ('WS_BS1', 'WS_BS2')),
    'Le package TLSi service transverse bénéficiaire n''est pas dans cette livraison, PDT-INF-934 p. 3.'::text;

  return query select
    'corpus_definitif'::text,
    false,
    'Tous les documents du package sont à l''état PROVISOIRE. Question Q11 au GIE.'::text;
end
$$;

comment on function public.sefi_readiness(uuid) is
  'Ce qui manque encore à la voie SEFi. Le pendant de gie_campaign_readiness() pour le B2, et sans aucun recouvrement avec elle.';

revoke all on function public.sefi_readiness(uuid) from public, anon;
grant execute on function public.sefi_readiness(uuid) to authenticated, service_role;
