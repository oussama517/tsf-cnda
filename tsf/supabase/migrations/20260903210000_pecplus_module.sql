-- =============================================================================
-- 20260903210000_pecplus_module
-- PEC+ — aide à la prise en charge. Un troisième module, isolé des deux autres.
-- Rollback : supabase/rollback/20260903210000_pecplus_module.sql
--
-- CE QUE CE LOT NE FAIT PAS
--
-- Il ne touche à aucune table existante, ni du B2 ni de SEFi. Pas une colonne
-- ajoutée, pas une fonction remplacée, pas un enum étendu. `facturation_engine()`
-- n'est pas modifiée : PEC+ n'est pas une voie de facturation, c'est une aide à
-- la décision qui précède la facture.
--
-- Il n'écrit RIEN dans une facture B2. RG_LPS_343 donne la correspondance entre
-- les données rendues par PEC+ et les positions du flux B2 ; cette table est
-- posée ici en RÉFÉRENCE, et `pecplus_proposition()` la lit pour montrer ce qui
-- serait renseigné. Le raccordement effectif toucherait `prescriptions` et le
-- sérialiseur B2, tous deux gelés : il sera proposé séparément.
--
-- IL N'Y A PAS DE COLONNE MOT DE PASSE, ET IL NE DOIT PAS Y EN AVOIR
--
-- SEL-MP-010 § 3.1 : « le couple identifiant / mot de passe ne doit pas être
-- conservé sans protection sur le disque dur de l'utilisateur, ni sur tout autre
-- système de stockage non volatile ». Une base de données EST un stockage non
-- volatile. Le mot de passe est donc fourni à chaque appel par la session et ne
-- traverse jamais cette base ; un contrôle structurel de la suite 39 refuse
-- l'apparition d'une colonne qui y ressemblerait.
--
-- SOURCES
--
-- FACT-SFG-037 v03.11 du 19/10/2016 (SFG), SEL-MP-010 v03.11 du 19/10/2016
-- (guide d'intégration), ServicePECB2_EXP_4.0.4.wsdl et ses XSD, PDT-INF-198
-- (corpus V02.13.00 du 09/12/2016), PDT-INF-219 v1.1, et les dix exemples
-- officiels de requêtes et réponses.
--
-- À la différence du corpus SEFi, ces documents ne sont PAS provisoires : la
-- page de garde de FACT-SFG-037 porte l'état RÉFÉRENCE. On peut donc écrire le
-- message exact, et non seulement en déclarer la place.
-- =============================================================================

create schema if not exists pecplus;
comment on schema pecplus is
  'Fonctions internes de PEC+. Aucun appel vers `app` (B2) ni vers `sefi` : les trois modules s''ignorent.';

revoke all on schema pecplus from public;
grant usage on schema pecplus to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Types.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_type where typname = 'pecplus_offer') then
    -- FACT-SFG-037 § 2.1 : deux offres, et le LPS est autorisé pour l'une ou
    -- pour l'autre (§ 2.3, « Autorisation LPS d'accès aux TLSi »).
    create type public.pecplus_offer as enum ('consultation', 'facturation');
  end if;

  if not exists (select 1 from pg_type where typname = 'pecplus_call_mode') then
    -- RG_LPS_319 : l'appel pour l'élaboration de la facture est soit automatisé,
    -- soit manuel, « selon le choix du Transporteur. Ce choix doit être
    -- paramétrable ».
    create type public.pecplus_call_mode as enum ('manuel', 'automatique');
  end if;

  if not exists (select 1 from pg_type where typname = 'pecplus_call_status') then
    create type public.pecplus_call_status as enum (
      'en_attente',   -- requête émise, réponse pas encore reçue
      'succes',       -- SE_MODALITEPECB2TRANSP exploitable
      'erreur_metier',    -- soap:Fault de code Sender, pec_ps_*
      'erreur_technique', -- soap:Fault de code Receiver, siram_*/pec_err_*
      'erreur_ssl',       -- négociation TLS, hors HTTP/SOAP — code 990
      'erreur_inconnue'   -- A1-3 : code 999 quand le système n'en fournit aucun
    );
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- Points d'accès.
--
-- CITÉS : SEL-MP-010 § 3.2.1 et § 3.2.2. L'action SOAP vient du `soapAction` du
-- WSDL, confirmée par les dix exemples officiels qui la portent aussi en
-- en-tête WS-Addressing `Action` (PDT-INF-219 explique pourquoi).
-- ---------------------------------------------------------------------------
create table if not exists public.pecplus_endpoints (
  environment        text primary key check (environment in ('test', 'production')),
  url                text not null check (btrim(url) <> ''),
  soap_action        text not null check (btrim(soap_action) <> ''),
  authorization_type text not null check (btrim(authorization_type) <> ''),
  source             text not null check (btrim(source) <> ''),
  confirmed          boolean not null default false
);

alter table public.pecplus_endpoints enable row level security;
revoke all on public.pecplus_endpoints from public, anon, authenticated;
grant select on public.pecplus_endpoints to authenticated;
grant all on public.pecplus_endpoints to service_role;

drop policy if exists pecplus_endpoints_read on public.pecplus_endpoints;
create policy pecplus_endpoints_read on public.pecplus_endpoints
  for select to authenticated using (true);

insert into public.pecplus_endpoints
  (environment, url, soap_action, authorization_type, source)
values
  ('test', 'https://qualiflps.services-ps.ameli.fr/lps',
   'urn:servicepecb2:4.0.1:calculer', '4',
   'SEL-MP-010 v03.11 § 3.2.1 ; soapAction de ServicePECB2_EXP_4.0.4.wsdl'),
  ('production', 'https://services-ps.ameli.fr/lps',
   'urn:servicepecb2:4.0.1:calculer', '4',
   'SEL-MP-010 v03.11 § 3.2.2 ; soapAction de ServicePECB2_EXP_4.0.4.wsdl')
on conflict (environment) do update set
  url = excluded.url, soap_action = excluded.soap_action,
  authorization_type = excluded.authorization_type, source = excluded.source;

comment on table public.pecplus_endpoints is
  'Adresses du téléservice PEC+, citées de SEL-MP-010 § 3.2. L''action SOAP reste « 4.0.1 » dans le WSDL 4.0.4 : c''est la valeur du contrat, on ne la corrige pas.';

-- ---------------------------------------------------------------------------
-- Le paramétrage par société — et le drapeau.
--
-- Table séparée de `companies`, pour la même raison que `sefi_settings` :
-- ajouter une colonne à `companies` serait toucher une table du B2.
--
-- Il n'y a PAS de colonne mot de passe. Voir l'en-tête du fichier.
-- ---------------------------------------------------------------------------
create table if not exists public.pecplus_settings (
  company_id uuid primary key references public.companies (id) on delete cascade,

  enabled     boolean not null default false,
  environment text not null default 'test'
    references public.pecplus_endpoints (environment) on update cascade,

  -- FACT-SFG-037 § 2.1 et § 2.3.
  offer public.pecplus_offer not null default 'consultation',

  -- SEL-MP-010 § 3.2 : numéro d'autorisation délivré par le CNDA, type « 4 ».
  -- Vide = non délivré. Distinct du numéro d'agrément B2 du type 6, et distinct
  -- de celui de SEFi.
  authorization_number text not null default '',

  -- SEL-MP-010 § 3.1 : « dans les contextes LPS et BAM, le n° d'émetteur doit
  -- être renseigné uniquement avec l'identifiant (ou login) utilisé par le
  -- Transporteur pour se connecter à Espace pro ». L'identifiant seul, jamais
  -- le mot de passe.
  espace_pro_login text not null default '',

  -- ContexteLPS/LPS : nom, version et instance déclarés au CNDA. L'instance est
  -- l'identifiant unique du logiciel, repris dans le nom du fichier de traces
  -- (SEL-MP-010 § 3.4).
  software_name     text not null default '',
  software_version  text not null default '',
  software_instance uuid,

  -- RG_LPS_318 et RG_LPS_319.
  call_enabled boolean not null default true,
  call_mode    public.pecplus_call_mode not null default 'manuel',

  -- SEL-MP-010 § 3.4 : « l'enregistrement de ces traces doit pouvoir être
  -- débrayé par le Transporteur », et l'export porte sur trois mois.
  traces_enabled         boolean  not null default true,
  traces_retention_months smallint not null default 3,

  -- § 3.1 : « déconnexion automatique après 30 mn maximum d'inactivité ; la
  -- durée peut être paramétrable sur le poste dans la limite des 30 mn ».
  session_timeout_minutes smallint not null default 30,

  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),

  constraint pecplus_settings_authorization_shape
    check (authorization_number = '' or authorization_number ~ '^[A-Za-z0-9._-]{1,32}$'),
  constraint pecplus_settings_login_shape
    check (espace_pro_login = '' or espace_pro_login ~ '^[A-Za-z0-9._@-]{1,64}$'),
  constraint pecplus_settings_session_cap
    check (session_timeout_minutes between 1 and 30),
  constraint pecplus_settings_traces_window
    check (traces_retention_months between 3 and 24)
);

alter table public.pecplus_settings enable row level security;
revoke all on public.pecplus_settings from public, anon, authenticated;
grant select on public.pecplus_settings to authenticated;
grant all on public.pecplus_settings to service_role;

drop policy if exists pecplus_settings_read_own on public.pecplus_settings;
create policy pecplus_settings_read_own on public.pecplus_settings
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.pecplus_settings is
  'Paramétrage PEC+ par société. `enabled` est le drapeau, faux par défaut. Aucune colonne ne porte le mot de passe Espace pro : SEL-MP-010 § 3.1 interdit sa conservation sur un support non volatile, ce qu''est une base de données.';

comment on column public.pecplus_settings.session_timeout_minutes is
  'Plafonné à 30 par contrainte : SEL-MP-010 § 3.1 autorise le paramétrage « dans la limite des 30 mn ». Une limite haute qui ne peut pas être dépassée vaut mieux qu''un contrôle applicatif qu''on peut contourner.';

-- ---------------------------------------------------------------------------
-- Référentiels d'entrée et de sortie.
--
-- Ils viennent tous de SEL-MP-010 § 2.2. Ils sont en table plutôt qu'en enum
-- parce que le guide annonce lui-même leur évolution : « dans cette version du
-- service PEC+, seules les valeurs 10, 13, 30 et 41 sont retournées ».
-- ---------------------------------------------------------------------------
create table if not exists public.pecplus_prestation_codes (
  code   text primary key,
  label  text not null check (btrim(label) <> ''),
  source text not null check (btrim(source) <> '')
);

alter table public.pecplus_prestation_codes enable row level security;
revoke all on public.pecplus_prestation_codes from public, anon, authenticated;
grant select on public.pecplus_prestation_codes to authenticated;
grant all on public.pecplus_prestation_codes to service_role;
drop policy if exists pecplus_prestation_codes_read on public.pecplus_prestation_codes;
create policy pecplus_prestation_codes_read on public.pecplus_prestation_codes
  for select to authenticated using (true);

insert into public.pecplus_prestation_codes (code, label, source) values
  ('ABA',     'Ambulance',                     'SEL-MP-010 § 2.2.1 DE_PEC_007 ; RG_LPS_323'),
  ('VSL',     'Véhicule sanitaire léger',      'SEL-MP-010 § 2.2.1 DE_PEC_007 ; RG_LPS_323'),
  ('ABA/VSL', 'Ambulance ou VSL',              'SEL-MP-010 § 2.2.1 DE_PEC_007 ; RG_LPS_323'),
  ('TXI',     'Taxi conventionné',             'SEL-MP-010 § 2.2.1 DE_PEC_007 ; RG_LPS_323')
on conflict (code) do update set label = excluded.label, source = excluded.source;

comment on table public.pecplus_prestation_codes is
  'Les quatre valeurs admises de DE_PEC_007. Pour TSF, seule « TXI » est employée : c''est un logiciel taxi, spécialité 56.';

create table if not exists public.pecplus_natures_assurance (
  code      text primary key,
  label     text not null check (btrim(label) <> ''),
  -- « Dans cette version du service PEC+, seules les valeurs 10, 13, 30 et 41
  -- sont retournées. » Les deux autres existent dans la nomenclature.
  returned  boolean not null,
  source    text not null check (btrim(source) <> '')
);

alter table public.pecplus_natures_assurance enable row level security;
revoke all on public.pecplus_natures_assurance from public, anon, authenticated;
grant select on public.pecplus_natures_assurance to authenticated;
grant all on public.pecplus_natures_assurance to service_role;
drop policy if exists pecplus_natures_assurance_read on public.pecplus_natures_assurance;
create policy pecplus_natures_assurance_read on public.pecplus_natures_assurance
  for select to authenticated using (true);

insert into public.pecplus_natures_assurance (code, label, returned, source) values
  ('10', 'Maladie',                    true,  'SEL-MP-010 § 2.2.2 DS_PEC_118'),
  ('13', 'Maladie régime local',       true,  'SEL-MP-010 § 2.2.2 DS_PEC_118'),
  ('22', 'Soins médicaux gratuits',    false, 'SEL-MP-010 § 2.2.2 DS_PEC_118'),
  ('30', 'Maternité',                  true,  'SEL-MP-010 § 2.2.2 DS_PEC_118'),
  ('41', 'Accident du travail',        true,  'SEL-MP-010 § 2.2.2 DS_PEC_118'),
  ('90', 'Prévention',                 false, 'SEL-MP-010 § 2.2.2 DS_PEC_118')
on conflict (code) do update set
  label = excluded.label, returned = excluded.returned, source = excluded.source;

create table if not exists public.pecplus_situations (
  code          text primary key,
  label         text not null check (btrim(label) <> ''),
  contract_type text not null check (contract_type ~ '^[0-9]{2}$'),
  source        text not null check (btrim(source) <> '')
);

alter table public.pecplus_situations enable row level security;
revoke all on public.pecplus_situations from public, anon, authenticated;
grant select on public.pecplus_situations to authenticated;
grant all on public.pecplus_situations to service_role;
drop policy if exists pecplus_situations_read on public.pecplus_situations;
create policy pecplus_situations_read on public.pecplus_situations
  for select to authenticated using (true);

insert into public.pecplus_situations (code, label, contract_type, source) values
  ('AME',   'Aide médicale de l''État, de base',        '00', 'SEL-MP-010 § 2.2.2 DS_PEC_122 et DS_PEC_123'),
  ('CMU-C', 'Couverture maladie universelle complémentaire', '89', 'SEL-MP-010 § 2.2.2 DS_PEC_122 et DS_PEC_123'),
  ('ACS A', 'Aide au paiement d''une complémentaire, contrat A', '91', 'SEL-MP-010 § 2.2.2 DS_PEC_122 et DS_PEC_123'),
  ('ACS B', 'Aide au paiement d''une complémentaire, contrat B', '92', 'SEL-MP-010 § 2.2.2 DS_PEC_122 et DS_PEC_123'),
  ('ACS C', 'Aide au paiement d''une complémentaire, contrat C', '93', 'SEL-MP-010 § 2.2.2 DS_PEC_122 et DS_PEC_123')
on conflict (code) do update set
  label = excluded.label, contract_type = excluded.contract_type, source = excluded.source;

comment on table public.pecplus_situations is
  'DS_PEC_122 et le type de contrat DS_PEC_123 qui lui correspond. L''occurrence COUVERTURE AMC de la réponse n''existe que dans ces cinq situations (SEL-MP-010 § 3.3.2.2).';

create table if not exists public.pecplus_reglement_destinations (
  code   text primary key check (code ~ '^[0-9]{2}$'),
  label  text not null check (btrim(label) <> ''),
  source text not null check (btrim(source) <> '')
);

alter table public.pecplus_reglement_destinations enable row level security;
revoke all on public.pecplus_reglement_destinations from public, anon, authenticated;
grant select on public.pecplus_reglement_destinations to authenticated;
grant all on public.pecplus_reglement_destinations to service_role;
drop policy if exists pecplus_reglement_destinations_read on public.pecplus_reglement_destinations;
create policy pecplus_reglement_destinations_read on public.pecplus_reglement_destinations
  for select to authenticated using (true);

insert into public.pecplus_reglement_destinations (code, label, source) values
  ('00', 'Hors tiers payant',                                    'SEL-MP-010 § 2.2.2 DS_PEC_125'),
  ('05', 'Tiers payant sur la part obligatoire uniquement',      'SEL-MP-010 § 2.2.2 DS_PEC_125'),
  ('15', 'Tiers payant sur la part obligatoire et complémentaire', 'SEL-MP-010 § 2.2.2 DS_PEC_125')
on conflict (code) do update set label = excluded.label, source = excluded.source;

-- ---------------------------------------------------------------------------
-- Le catalogue d'erreurs — annexe 1 de SEL-MP-010.
--
-- Il est en table parce que le guide le dit lui-même : « la liste des messages
-- d'erreur décrits ci-dessous est évolutive ». Une liste en dur vieillirait
-- sans qu'on s'en aperçoive.
-- ---------------------------------------------------------------------------
create table if not exists public.pecplus_errors (
  code       text primary key,
  fault_code text not null check (fault_code in ('Sender', 'Receiver', 'SSL', 'Autre')),
  reason     text not null check (btrim(reason) <> ''),
  detail     text not null default '',
  severity   text not null default '',
  source     text not null check (btrim(source) <> '')
);

alter table public.pecplus_errors enable row level security;
revoke all on public.pecplus_errors from public, anon, authenticated;
grant select on public.pecplus_errors to authenticated;
grant all on public.pecplus_errors to service_role;
drop policy if exists pecplus_errors_read on public.pecplus_errors;
create policy pecplus_errors_read on public.pecplus_errors
  for select to authenticated using (true);

insert into public.pecplus_errors (code, fault_code, reason, detail, severity, source) values
  ('990', 'SSL', 'Erreur générique de connexion SSL', '', '', 'SEL-MP-010 annexe A1-1'),

  ('pec_ps_8',  'Sender', 'Ce service n''est pas ouvert pour cette nature de prestation', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_10', 'Sender', 'La date de réalisation est antérieure à la date de prescription', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_12', 'Sender', 'Pour les soins en rapport avec le L 115, merci d''adresser les pièces papiers à la CNMSS, Département des soins médicaux gratuits, 247 avenue Jacques Cartier, 83090 Toulon Cedex 9', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_13', 'Sender', 'Le bénéficiaire est inconnu pour cet assuré. Veuillez vérifier sa date de naissance ou, le cas échéant, vous rapprocher de celui-ci.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_15', 'Sender', 'Le NIR renseigné est inconnu. Veuillez demander l''attestation de l''assuré afin de connaître sa caisse d''affiliation et vérifier son numéro d''immatriculation.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_17', 'Sender', 'Les champs obligatoires ne sont pas renseignés', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_18', 'Sender', 'La date de prescription est antérieure à la date de naissance du patient. Veuillez vérifier sa valeur.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_19', 'Sender', 'Pas de réponse possible à ce jour. Ce régime sera intégré au service prochainement.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_20', 'Sender', 'Date de début de prestation antérieure à 2 ans + 3 mois', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_21', 'Sender', 'La date de réalisation est postérieure à la date de décès du patient. Veuillez vérifier sa valeur.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_22', 'Sender', 'La date de réalisation est antérieure à la date de naissance du patient. Veuillez vérifier sa valeur.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_23', 'Sender', 'Le bénéficiaire n''a pas de droits ouverts', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_31', 'Sender', 'La date de naissance est postérieure à la date de détermination des droits', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_32', 'Sender', 'Le bénéficiaire n''a pas de droits ouverts', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_33', 'Sender', 'Le bénéficiaire n''a pas de droits ouverts', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_34', 'Sender', 'Le bénéficiaire n''a pas de droits ouverts', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_37', 'Sender', 'Le bénéficiaire n''a pas de droits ouverts', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_39', 'Sender', 'La donnée clé du NIR est incorrecte', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_40', 'Sender', 'Le bénéficiaire n''a pas de droits ouverts', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_41', 'Sender', 'Le régime [nom du régime] ne gère pas les AT/MP', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_42', 'Sender', 'La date de l''AT ou l''identifiant de l''AT doivent obligatoirement être renseigné.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_43', 'Sender', 'Le bénéficiaire n''a aucun droit', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_44', 'Sender', 'Pas de correspondance dans notre référentiel assurés.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_50', 'Sender', 'La date de prestation est postérieure à la date du jour.', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_85', 'Sender', 'L''AT/MP est inconnu au référentiel', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_86', 'Sender', 'L''AT/MP est invalide', '', '', 'SEL-MP-010 annexe A1-2'),
  ('pec_ps_87', 'Sender', 'La date de prescription est antérieure à la date de l''AT/MP', '', '', 'SEL-MP-010 annexe A1-2'),

  ('siram_20', 'Sender', 'Vous ne disposez pas des droits suffisants pour accéder à ce service.',
   'pec_err_msa_100 — Ce service n''est pas autorisé pour le partenaire MSA', 'fatale', 'SEL-MP-010 annexe A1-2'),
  ('siram_10', 'Sender', 'Une erreur technique survenue sur votre poste de travail empêche le traitement de votre demande. Vous pouvez renouveler votre demande. Si le problème persiste, contactez l''éditeur du progiciel ou votre responsable informatique.',
   'pec_err_msa_101 — Ce flux n''est pas valide', 'fatale', 'SEL-MP-010 annexe A1-2'),
  ('siram_40', 'Receiver', 'Le service est temporairement inaccessible. Veuillez renouveler votre demande ultérieurement.',
   'pec_err_msa_102 à 105, pec_err_technique_101 à 111, 300, 900, e1t — voir SEL-MP-010 annexe A1-2', '', 'SEL-MP-010 annexe A1-2'),

  ('999', 'Autre', 'Service PEC+ : une erreur est survenue lors de l''appel au service. La demande n''a pas pu aboutir. Contactez votre support technique si l''erreur persiste.',
   'Code de repli imposé par SEL-MP-010 annexe A1-3 quand le système ne fournit aucun code.', '', 'SEL-MP-010 annexe A1-3')
on conflict (code) do update set
  fault_code = excluded.fault_code, reason = excluded.reason,
  detail = excluded.detail, severity = excluded.severity, source = excluded.source;

comment on table public.pecplus_errors is
  'Annexe 1 de SEL-MP-010. Le guide précise que la liste « est évolutive » : elle vit donc en table, et un code inconnu se traite par le repli 999 de l''annexe A1-3 plutôt que par un échec.';

-- ---------------------------------------------------------------------------
-- Le journal des appels.
--
-- Il porte à la fois la pièce brute et les champs que le fichier de traces de
-- SEL-MP-010 § 3.4 exige. Les deux ne se confondent pas : la trace est anonyme
-- et exportable, le journal ne l'est pas et ne sort pas de la base.
-- ---------------------------------------------------------------------------
create table if not exists public.pecplus_requests (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete cascade,

  -- MES_ID : le MessageID de l'en-tête WS-Addressing de la requête.
  message_id text not null check (btrim(message_id) <> ''),

  -- DH_REQ et DH_REP, horodatés à la microseconde comme l'exige § 3.4.
  requested_at timestamptz not null default clock_timestamp(),
  responded_at timestamptz,

  request_raw  text not null,
  response_raw text,

  status public.pecplus_call_status not null default 'en_attente',

  -- Données d'entrée conservées telles quelles (§ 3.4 : « au même format dans
  -- le fichier trace que dans la requête »).
  de_prescription_date date,       -- DE_PEC_005
  de_prestation_date   date,       -- DE_PEC_006
  de_prestation_code   text not null default '',  -- DE_PEC_007
  de_indic_atmp        boolean not null default false, -- DE_PEC_010
  de_indic_ald         boolean not null default false, -- DE_PEC_011
  de_indic_pec100      boolean not null default false, -- DE_PEC_012
  de_indic_l115        boolean not null default false, -- DE_PEC_013
  de_atmp_date         date,       -- DE_PEC_008
  de_atmp_id           text not null default '',      -- DE_PEC_009

  -- Données de sortie.
  ds_grand_regime      text not null default '',  -- DS_PEC_115
  ds_caisse            text not null default '',  -- DS_PEC_116
  ds_centre            text not null default '',  -- DS_PEC_117
  ds_nature_assurance  text not null default '',  -- DS_PEC_118
  ds_date_maternite    date,                      -- DS_PEC_119
  ds_rang_beneficiaire text not null default '',  -- DS_PEC_120
  ds_situation         text not null default '',  -- DS_PEC_122
  ds_type_contrat      text not null default '',  -- DS_PEC_123
  ds_organisme_compl   text not null default '',  -- DS_PEC_124
  ds_destinataire_regl text not null default '',  -- DS_PEC_125
  ds_justif_exo        text not null default '',  -- DS_PEC_126
  ds_taux              numeric(5,2),              -- DS_PEC_127
  ds_tp_amo            boolean,                   -- DS_PEC_130
  ds_tp_amc            boolean,                   -- DS_PEC_131

  -- ID_COD et ID_MERR du fichier de traces.
  error_code  text not null default '',
  error_motif text not null default '',

  -- Rattachements facultatifs, en `set null` : PEC+ n'empêche jamais une
  -- suppression que le B2 accepte aujourd'hui.
  transport_job_id uuid,
  prescription_id  uuid,

  environment text not null default 'test' check (environment in ('test', 'production')),
  retain_until date not null,

  constraint pecplus_requests_response_pairs
    check ((responded_at is null) = (response_raw is null)),
  constraint pecplus_requests_atmp_coherent
    check (
      -- DE_PEC_008 et DE_PEC_009 : « lorsque l'indicateur soins en rapport avec
      -- AT/MP n'est pas positionné, la date de l'AT/MP est nécessairement non
      -- renseignée », idem pour l'identifiant.
      (de_indic_atmp and (de_atmp_date is not null or btrim(de_atmp_id) <> ''))
      or (not de_indic_atmp and de_atmp_date is null and btrim(de_atmp_id) = '')
    ),
  foreign key (transport_job_id, company_id)
    references public.transport_jobs (id, company_id) on delete set null (transport_job_id),
  foreign key (prescription_id, company_id)
    references public.prescriptions (id, company_id) on delete set null (prescription_id)
);

create index if not exists pecplus_requests_company_idx
  on public.pecplus_requests (company_id, requested_at desc);
create index if not exists pecplus_requests_message_idx
  on public.pecplus_requests (company_id, message_id);
create index if not exists pecplus_requests_retention_idx
  on public.pecplus_requests (retain_until);

alter table public.pecplus_requests enable row level security;
revoke all on public.pecplus_requests from public, anon, authenticated;
grant select on public.pecplus_requests to authenticated;
grant all on public.pecplus_requests to service_role;

drop policy if exists pecplus_requests_read_own on public.pecplus_requests;
create policy pecplus_requests_read_own on public.pecplus_requests
  for select to authenticated
  using (company_id = app.current_company_id());

comment on table public.pecplus_requests is
  'Journal des appels PEC+ : requête et réponse brutes, données DE_PEC_* envoyées, données DS_PEC_* reçues, code et motif d''erreur. Sert aussi de source au fichier de traces anonyme de SEL-MP-010 § 3.4.';

-- Le journal est une pièce : on ne le réécrit pas, on le complète une fois.
create or replace function pecplus.requests_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    if current_setting('pecplus.purge', true) = 'on'
       and old.retain_until < current_date then
      return old;
    end if;
    raise exception 'Un appel PEC+ ne se supprime pas avant sa date de rétention (%).', old.retain_until
      using errcode = '42501', hint = 'pecplus_request_immutable';
  end if;

  if old.response_raw is not null then
    raise exception 'La réponse de l''appel % est déjà consignée.', old.id
      using errcode = '42501', hint = 'pecplus_request_immutable';
  end if;

  if new.id <> old.id
     or new.company_id  <> old.company_id
     or new.message_id  <> old.message_id
     or new.requested_at <> old.requested_at
     or new.request_raw <> old.request_raw
     or new.environment <> old.environment then
    raise exception 'Seule la réponse d''un appel PEC+ peut être complétée.'
      using errcode = '42501', hint = 'pecplus_request_immutable';
  end if;

  return new;
end
$$;

drop trigger if exists pecplus_requests_immutable on public.pecplus_requests;
create trigger pecplus_requests_immutable
  before update or delete on public.pecplus_requests
  for each row execute function pecplus.requests_append_only();

-- ---------------------------------------------------------------------------
-- La correspondance PEC+ → B2, en RÉFÉRENCE et rien de plus.
--
-- RG_LPS_343. Ces positions ne sont PAS appliquées par ce lot : les écrire dans
-- une facture toucherait `prescriptions` et le sérialiseur B2, tous deux gelés.
-- La table sert à montrer au transporteur ce qui serait renseigné, et à préparer
-- une proposition de raccordement.
-- ---------------------------------------------------------------------------
create table if not exists public.pecplus_b2_mapping (
  pec_reference text primary key,
  b2_label      text not null check (btrim(b2_label) <> ''),
  b2_record     text not null check (btrim(b2_record) <> ''),
  b2_position   text not null check (btrim(b2_position) <> ''),
  b2_format     text not null check (btrim(b2_format) <> ''),
  note          text not null default '',
  source        text not null check (btrim(source) <> '')
);

alter table public.pecplus_b2_mapping enable row level security;
revoke all on public.pecplus_b2_mapping from public, anon, authenticated;
grant select on public.pecplus_b2_mapping to authenticated;
grant all on public.pecplus_b2_mapping to service_role;
drop policy if exists pecplus_b2_mapping_read on public.pecplus_b2_mapping;
create policy pecplus_b2_mapping_read on public.pecplus_b2_mapping
  for select to authenticated using (true);

insert into public.pecplus_b2_mapping
  (pec_reference, b2_label, b2_record, b2_position, b2_format, note, source)
values
  ('DS_PEC_115', 'Code grand régime',        '2A', '49-50',   '2N', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_116', 'N° caisse gestionnaire',   '2A', '51-53',   '3N', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_117', 'N° centre gestionnaire',   '2A', '54-57',   '4N',
   'Si la donnée restituée fait moins de 4 caractères, cadrer à droite et compléter par des zéros à gauche.',
   'FACT-SFG-037 RG_LPS_343, précision (1)'),
  ('DS_PEC_118', 'Nature d''assurance',      '2A', '77-78',   '2N', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_119', 'Date maternité',           '2A', '80-85',   'AAMMJJ', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_120', 'Rang de bénéficiaire',     '2A', '103-104', '2A', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_125', 'Destinataire de règlement','2A', '115-116', '2A',
   'Positionné par le LPS selon la précision (2) de RG_LPS_343.',
   'FACT-SFG-037 RG_LPS_343, précision (2)'),
  ('DS_PEC_123', 'Type de contrat souscrit auprès d''un organisme complémentaire', '2A', '117-118', '2N', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_124', 'N° d''organisme complémentaire', '2A', '119-128', '10A', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_126', 'Justification exonération du ticket modérateur', '4A', '54', '1N', '', 'FACT-SFG-037 RG_LPS_343'),
  ('DS_PEC_127', 'Taux applicable à la prestation', '4A', '103-105', '3N', '', 'FACT-SFG-037 RG_LPS_343')
on conflict (pec_reference) do update set
  b2_label = excluded.b2_label, b2_record = excluded.b2_record,
  b2_position = excluded.b2_position, b2_format = excluded.b2_format,
  note = excluded.note, source = excluded.source;

comment on table public.pecplus_b2_mapping is
  'RG_LPS_343, en référence seulement. AUCUNE de ces positions n''est écrite par ce module : le raccordement au sérialiseur B2 toucherait une chaîne gelée et sera proposé séparément.';

-- =============================================================================
-- Le drapeau.
-- =============================================================================

create or replace function pecplus.actif(p_company_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select s.enabled from public.pecplus_settings s where s.company_id = p_company_id),
    false
  );
$$;

comment on function pecplus.actif(uuid) is
  'Le seul point qui dit si PEC+ est ouvert pour une société. Absence de ligne = désactivé.';

create or replace function pecplus.exiger_actif(p_company_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not pecplus.actif(p_company_id) then
    raise exception 'Le service PEC+ n''est pas activé pour cette société.'
      using errcode = '42501', hint = 'pecplus_desactive';
  end if;
end
$$;

-- =============================================================================
-- Contrôles d'entrée — SEL-MP-010 § 2.2.1.
--
-- Le service contrôle ces données ; les contrôler avant l'appel évite un
-- aller-retour réseau et un code d'erreur pour une faute qu'on savait détecter.
-- Aucune de ces règles n'est inventée : chacune est une phrase du guide.
-- =============================================================================

create or replace function public.pecplus_controler_entree(
  p_prescription_date date,
  p_prestation_date   date,
  p_prestation_code   text,
  p_birth_date        date,
  p_indic_atmp        boolean default false,
  p_atmp_date         date default null,
  p_atmp_id           text default ''
)
returns table (code text, message text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if p_prescription_date is null or p_prestation_date is null then
    return query select 'DE_PEC_005/006'::text,
      'La date de prescription et la date de réalisation sont obligatoires.'::text;
  end if;

  if p_prestation_code is null
     or not exists (select 1 from public.pecplus_prestation_codes c where c.code = p_prestation_code) then
    return query select 'DE_PEC_007'::text,
      'Le code prestation doit valoir ABA, VSL, ABA/VSL ou TXI.'::text;
  end if;

  if p_prescription_date is not null and p_prestation_date is not null
     and p_prescription_date > p_prestation_date then
    return query select 'DE_PEC_005'::text,
      'La date de prescription doit être antérieure ou égale à la date de réalisation.'::text;
  end if;

  if p_prescription_date is not null and p_prescription_date > current_date then
    return query select 'DE_PEC_005'::text,
      'La date de prescription doit être antérieure ou égale à la date du jour.'::text;
  end if;

  if p_prescription_date is not null and p_birth_date is not null
     and p_prescription_date < p_birth_date then
    return query select 'DE_PEC_005'::text,
      'La date de prescription doit être postérieure ou égale à la date de naissance du bénéficiaire.'::text;
  end if;

  if p_prestation_date is not null and p_prestation_date > current_date then
    return query select 'DE_PEC_006'::text,
      'La date de réalisation doit être antérieure ou égale à la date du jour.'::text;
  end if;

  -- « Dans le délai de 2 ans + 3 mois par rapport à la date du jour (délai de
  -- forclusion). »
  if p_prestation_date is not null
     and p_prestation_date < (current_date - interval '2 years' - interval '3 months')::date then
    return query select 'DE_PEC_006'::text,
      'La date de réalisation dépasse le délai de forclusion de 2 ans et 3 mois.'::text;
  end if;

  if p_indic_atmp then
    if p_atmp_date is null and btrim(coalesce(p_atmp_id, '')) = '' then
      return query select 'DE_PEC_008/009'::text,
        'En cas d''AT/MP, la date de l''AT/MP ou son identifiant doit être renseigné.'::text;
    end if;
    if p_atmp_date is not null and p_prescription_date is not null
       and p_atmp_date > p_prescription_date then
      return query select 'DE_PEC_008'::text,
        'La date de l''AT/MP doit être antérieure ou égale à la date de prescription.'::text;
    end if;
    if p_atmp_date is not null and p_prestation_date is not null
       and p_prestation_date < p_atmp_date then
      return query select 'DE_PEC_006'::text,
        'La date de réalisation doit être postérieure ou égale à la date de l''AT/MP.'::text;
    end if;
  else
    if p_atmp_date is not null or btrim(coalesce(p_atmp_id, '')) <> '' then
      return query select 'DE_PEC_008/009'::text,
        'Sans indicateur AT/MP, ni la date ni l''identifiant de l''AT/MP ne doivent être renseignés.'::text;
    end if;
  end if;
end
$$;

comment on function public.pecplus_controler_entree(date, date, text, date, boolean, date, text) is
  'Les contrôles que SEL-MP-010 § 2.2.1 énonce pour les données d''entrée. Rend une ligne par écart ; aucune ligne signifie que l''appel peut partir.';

revoke all on function public.pecplus_controler_entree(date, date, text, date, boolean, date, text) from public, anon;
grant execute on function public.pecplus_controler_entree(date, date, text, date, boolean, date, text) to authenticated, service_role;

-- =============================================================================
-- Journalisation.
-- =============================================================================

create or replace function public.pecplus_journaliser_appel(
  p_company_id       uuid,
  p_message_id       text,
  p_request_raw      text,
  p_prescription_date date default null,
  p_prestation_date   date default null,
  p_prestation_code   text default '',
  p_indic_atmp        boolean default false,
  p_indic_ald         boolean default false,
  p_indic_pec100      boolean default false,
  p_indic_l115        boolean default false,
  p_atmp_date         date default null,
  p_atmp_id           text default '',
  p_transport_job_id  uuid default null,
  p_prescription_id   uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_settings public.pecplus_settings;
  v_id       uuid;
begin
  perform pecplus.exiger_actif(p_company_id);
  select * into v_settings from public.pecplus_settings s where s.company_id = p_company_id;

  insert into public.pecplus_requests (
    company_id, message_id, request_raw,
    de_prescription_date, de_prestation_date, de_prestation_code,
    de_indic_atmp, de_indic_ald, de_indic_pec100, de_indic_l115,
    de_atmp_date, de_atmp_id,
    transport_job_id, prescription_id, environment, retain_until
  ) values (
    p_company_id, p_message_id, p_request_raw,
    p_prescription_date, p_prestation_date, coalesce(p_prestation_code, ''),
    p_indic_atmp, p_indic_ald, p_indic_pec100, p_indic_l115,
    p_atmp_date, coalesce(p_atmp_id, ''),
    p_transport_job_id, p_prescription_id, v_settings.environment,
    (current_date + make_interval(months => v_settings.traces_retention_months))::date
  )
  returning id into v_id;

  return v_id;
end
$$;

comment on function public.pecplus_journaliser_appel is
  'Consigne un appel PEC+. Refuse tant que le drapeau est baissé. Le mot de passe n''est pas un paramètre : il ne traverse jamais cette base.';

create or replace function public.pecplus_journaliser_reponse(
  p_request_id  uuid,
  p_response_raw text,
  p_status      public.pecplus_call_status,
  p_grand_regime text default '',
  p_caisse       text default '',
  p_centre       text default '',
  p_nature_assurance text default '',
  p_date_maternite   date default null,
  p_rang_beneficiaire text default '',
  p_situation        text default '',
  p_type_contrat     text default '',
  p_organisme_compl  text default '',
  p_destinataire_regl text default '',
  p_justif_exo       text default '',
  p_taux             numeric default null,
  p_tp_amo           boolean default null,
  p_tp_amc           boolean default null,
  p_error_code       text default '',
  p_error_motif      text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid;
begin
  select r.company_id into v_company from public.pecplus_requests r where r.id = p_request_id;
  if v_company is null then
    raise exception 'Appel PEC+ introuvable : %.', p_request_id
      using errcode = 'P0002', hint = 'pecplus_appel_introuvable';
  end if;
  perform pecplus.exiger_actif(v_company);

  update public.pecplus_requests set
    response_raw = p_response_raw,
    responded_at = clock_timestamp(),
    status       = p_status,
    ds_grand_regime      = coalesce(p_grand_regime, ''),
    ds_caisse            = coalesce(p_caisse, ''),
    ds_centre            = coalesce(p_centre, ''),
    ds_nature_assurance  = coalesce(p_nature_assurance, ''),
    ds_date_maternite    = p_date_maternite,
    ds_rang_beneficiaire = coalesce(p_rang_beneficiaire, ''),
    ds_situation         = coalesce(p_situation, ''),
    ds_type_contrat      = coalesce(p_type_contrat, ''),
    ds_organisme_compl   = coalesce(p_organisme_compl, ''),
    ds_destinataire_regl = coalesce(p_destinataire_regl, ''),
    ds_justif_exo        = coalesce(p_justif_exo, ''),
    ds_taux              = p_taux,
    ds_tp_amo            = p_tp_amo,
    ds_tp_amc            = p_tp_amc,
    error_code           = coalesce(p_error_code, ''),
    error_motif          = coalesce(p_error_motif, '')
  where id = p_request_id;
end
$$;

revoke all on function public.pecplus_journaliser_appel(
  uuid, text, text, date, date, text, boolean, boolean, boolean, boolean,
  date, text, uuid, uuid) from public, anon, authenticated;
grant execute on function public.pecplus_journaliser_appel(
  uuid, text, text, date, date, text, boolean, boolean, boolean, boolean,
  date, text, uuid, uuid) to service_role;

revoke all on function public.pecplus_journaliser_reponse(
  uuid, text, public.pecplus_call_status, text, text, text, text, date, text,
  text, text, text, text, text, numeric, boolean, boolean, text, text)
  from public, anon, authenticated;
grant execute on function public.pecplus_journaliser_reponse(
  uuid, text, public.pecplus_call_status, text, text, text, text, date, text,
  text, text, text, text, text, numeric, boolean, boolean, text, text)
  to service_role;

-- =============================================================================
-- Le fichier de traces — SEL-MP-010 § 3.4.
--
-- L'ORDRE DES COLONNES EST NORMATIF : « les pages suivantes décrivent l'ordre et
-- la nature des données à inscrire dans chaque enregistrement et également les
-- noms à utiliser pour nommer les en-têtes de colonne ».
--
-- L'ANONYMISATION AUSSI : « le NIR et la date de naissance seront remplacés par
-- des X ». Ils ne figurent donc dans aucune colonne — ce module ne les met même
-- pas dans le journal, ce qui rend l'oubli impossible.
-- =============================================================================

create or replace function public.pecplus_traces(
  p_company_id uuid default null,
  p_from       date default null,
  p_to         date default null
)
returns table (
  "IdentUtilisateur"  text,
  "MessageID"   text,
  "DateHeureRequetePEC"   text,
  "DateHeureReponsePEC"   text,
  "DE_PEC_005_DatePrescription"  text,
  "DE_PEC_006_DatePrestation"  text,
  "DE_PEC_007_CodePrestation"  text,
  "DE_PEC_010_IndicATMP"  text,
  "DE_PEC_011_IndicALD"   text,
  "DE_PEC_012_IndicPEC100" text,
  "DE_PEC_013_IndicL115"  text,
  "DE_PEC_008_DateATMP" text,
  "DE_PEC_009_IdentATMP" text,
  "DS_PEC_115_CodeGdRegime"   text,
  "DS_PEC_116_NoCaisseGest"  text,
  "DS_PEC_117_NoCentreGest"  text,
  "DS_PEC_118_CodeNatAssurance"  text,
  "DS_PEC_119_DateMaternite"  text,
  "DS_PEC_120_RangBeneficiaire"  text,
  "DS_PEC_122_IndicSituationPart"   text,
  "DS_PEC_123_TypeContrat"    text,
  "DS_PEC_124_NoOrgCompl"  text,
  "DS_PEC_125_DestReglt"  text,
  "DS_PEC_126_JustifExoTM"   text,
  "DS_PEC_127_TauxPrestation"  text,
  "DS_PEC_130_IndicTPReglt" text,
  "DS_PEC_131_IndicTPReglt" text,
  "CodeErreurServicePEC"   text,
  "MotifErreurServicePEC"  text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    s.espace_pro_login,
    r.message_id,
    to_char(r.requested_at at time zone 'UTC', 'YYYYMMDDHH24MISSUS'),
    coalesce(to_char(r.responded_at at time zone 'UTC', 'YYYYMMDDHH24MISSUS'), ''),
    coalesce(to_char(r.de_prescription_date, 'YYYY-MM-DD'), ''),
    coalesce(to_char(r.de_prestation_date, 'YYYY-MM-DD'), ''),
    r.de_prestation_code,
    case when r.de_indic_atmp then 'AT' else '' end,
    case when r.de_indic_ald then 'ALD' else '' end,
    case when r.de_indic_pec100 then 'CDP100' else '' end,
    case when r.de_indic_l115 then 'L115' else '' end,
    coalesce(to_char(r.de_atmp_date, 'YYYY-MM-DD'), ''),
    r.de_atmp_id,
    r.ds_grand_regime,
    r.ds_caisse,
    r.ds_centre,
    r.ds_nature_assurance,
    coalesce(to_char(r.ds_date_maternite, 'YYYY-MM-DD'), ''),
    r.ds_rang_beneficiaire,
    r.ds_situation,
    r.ds_type_contrat,
    r.ds_organisme_compl,
    r.ds_destinataire_regl,
    r.ds_justif_exo,
    coalesce(trim(trailing '.' from trim(trailing '0' from to_char(r.ds_taux, 'FM990.99'))), ''),
    case when r.ds_tp_amo is null then '' when r.ds_tp_amo then 'OUI' else 'NON' end,
    case when r.ds_tp_amc is null then '' when r.ds_tp_amc then 'OUI' else 'NON' end,
    r.error_code,
    r.error_motif
  from public.pecplus_requests r
  join public.pecplus_settings s on s.company_id = r.company_id
  where r.company_id = coalesce(p_company_id, app.current_company_id())
    and s.traces_enabled
    and r.requested_at >= coalesce(p_from, current_date - interval '3 months')
    and r.requested_at <  coalesce(p_to, current_date) + interval '1 day'
  order by r.requested_at;
$$;

comment on function public.pecplus_traces(uuid, date, date) is
  'Le fichier de traces de SEL-MP-010 § 3.4, dans l''ordre normatif des colonnes et sous les noms exacts de la colonne « Nom de l''en-tête de la colonne ». Ni NIR ni date de naissance n''y figurent : ils ne sont pas conservés, ce qui rend l''anonymisation structurelle et non déclarative.';

revoke all on function public.pecplus_traces(uuid, date, date) from public, anon;
grant execute on function public.pecplus_traces(uuid, date, date) to authenticated, service_role;

create or replace function public.pecplus_nom_fichier_traces(
  p_company_id uuid,
  p_increment  integer,
  p_created_on date default current_date
)
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  -- SEL-MP-010 § 3.4 : PECTPIACS_traces_<nom>_<version>_<AAAAMMJJ>_<incrément>_<UUID>.csv
  select format('PECTPIACS_traces_%s_%s_%s_%s_%s.csv',
    s.software_name, s.software_version,
    to_char(p_created_on, 'YYYYMMDD'), p_increment, s.software_instance)
  from public.pecplus_settings s where s.company_id = p_company_id;
$$;

comment on function public.pecplus_nom_fichier_traces(uuid, integer, date) is
  'Le nom du fichier de traces, au gabarit exact de SEL-MP-010 § 3.4. Le nom et la version sont ceux déclarés au CNDA ; l''UUID est l''identifiant unique de l''instance du logiciel.';

revoke all on function public.pecplus_nom_fichier_traces(uuid, integer, date) from public, anon;
grant execute on function public.pecplus_nom_fichier_traces(uuid, integer, date) to authenticated, service_role;

create or replace function public.pecplus_purger_traces(p_company_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_deleted integer;
begin
  perform set_config('pecplus.purge', 'on', true);
  delete from public.pecplus_requests r
  where r.company_id = p_company_id and r.retain_until < current_date;
  get diagnostics v_deleted = row_count;
  perform set_config('pecplus.purge', 'off', true);
  return v_deleted;
end
$$;

revoke all on function public.pecplus_purger_traces(uuid) from public, anon, authenticated;
grant execute on function public.pecplus_purger_traces(uuid) to service_role;

-- =============================================================================
-- La proposition — F03 et F04, sans rien écrire.
--
-- FACT-SFG-037 F03 : « le LPS doit donner la possibilité au Transporteur de
-- valider, annuler ou modifier les données retournées par le service ». Cette
-- fonction MONTRE ce que la réponse renseignerait ; elle n'écrit rien nulle
-- part, et surtout pas dans une facture B2.
-- =============================================================================

create or replace function public.pecplus_proposition(p_request_id uuid)
returns table (
  pec_reference text,
  b2_label      text,
  b2_record     text,
  b2_position   text,
  valeur        text,
  note          text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    m.pec_reference, m.b2_label, m.b2_record, m.b2_position,
    case m.pec_reference
      when 'DS_PEC_115' then r.ds_grand_regime
      when 'DS_PEC_116' then r.ds_caisse
      -- Précision (1) de RG_LPS_343 : cadrage à droite sur quatre caractères,
      -- complété par des zéros à gauche.
      when 'DS_PEC_117' then case when r.ds_centre = '' then '' else lpad(r.ds_centre, 4, '0') end
      when 'DS_PEC_118' then r.ds_nature_assurance
      when 'DS_PEC_119' then coalesce(to_char(r.ds_date_maternite, 'YYMMDD'), '')
      when 'DS_PEC_120' then r.ds_rang_beneficiaire
      when 'DS_PEC_123' then r.ds_type_contrat
      when 'DS_PEC_124' then r.ds_organisme_compl
      when 'DS_PEC_125' then r.ds_destinataire_regl
      when 'DS_PEC_126' then r.ds_justif_exo
      when 'DS_PEC_127' then coalesce(to_char(r.ds_taux, 'FM999'), '')
      else ''
    end,
    m.note
  from public.pecplus_requests r
  cross join public.pecplus_b2_mapping m
  -- Pas de filtre sur la société ici : la fonction est `security invoker`, et
  -- la RLS de `pecplus_requests` fait déjà ce travail pour un utilisateur
  -- authentifié. Le répéter empêcherait le rôle de service de l'appeler.
  where r.id = p_request_id
  order by m.b2_record, m.b2_position;
$$;

comment on function public.pecplus_proposition(uuid) is
  'Ce que la réponse PEC+ renseignerait dans la facture B2, position par position. LECTURE SEULE : rien n''est écrit, ni dans `prescriptions`, ni dans le sérialiseur. Le raccordement effectif touche une chaîne gelée et doit être proposé avant d''être appliqué.';

revoke all on function public.pecplus_proposition(uuid) from public, anon;
grant execute on function public.pecplus_proposition(uuid) to authenticated, service_role;

-- =============================================================================
-- État de préparation.
-- =============================================================================

create or replace function public.pecplus_readiness(p_company_id uuid default null)
returns table (item text, ready boolean, detail text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_company  uuid := coalesce(p_company_id, app.current_company_id());
  v_settings public.pecplus_settings;
begin
  select * into v_settings from public.pecplus_settings s where s.company_id = v_company;

  return query select 'drapeau'::text, coalesce(v_settings.enabled, false),
    case when coalesce(v_settings.enabled, false)
      then 'PEC+ activé pour cette société.'
      else 'PEC+ désactivé. État par défaut.' end::text;

  return query select 'compte_espace_pro'::text,
    coalesce(btrim(v_settings.espace_pro_login), '') <> '',
    'Identifiant Espace pro du transporteur (https://espacepro.ameli.fr). Le code provisoire arrive par courrier postal sous huit jours. Le mot de passe n''est jamais stocké.'::text;

  return query select 'numero_autorisation'::text,
    coalesce(btrim(v_settings.authorization_number), '') <> '',
    'Numéro d''autorisation CNDA de type « 4 », SEL-MP-010 § 3.2. Distinct du numéro d''agrément B2 et de celui de SEFi.'::text;

  return query select 'identite_logiciel'::text,
    coalesce(btrim(v_settings.software_name), '') <> ''
      and coalesce(btrim(v_settings.software_version), '') <> ''
      and v_settings.software_instance is not null,
    'Nom, version et UUID d''instance déclarés au CNDA ; ils composent le nom du fichier de traces.'::text;

  return query select 'cadre_interoperabilite'::text, false,
    'Le cadre d''interopérabilité CI-CNAMTS-DC v1.0.2, cité comme normatif par SEL-MP-010 § 1.2, n''est pas dans le package livré. PDT-INF-198 le liste pourtant dans le corpus V02.13.00.'::text;

  return query select 'offre_declaree'::text, v_settings.offer is not null,
    format('Offre retenue : %s. FACT-SFG-037 § 2.3 : le LPS est autorisé soit en mode consultation, soit en mode facturation.',
           coalesce(v_settings.offer::text, 'aucune'))::text;
end
$$;

comment on function public.pecplus_readiness(uuid) is
  'Ce qui manque encore à PEC+. Sans recouvrement avec gie_campaign_readiness() (B2) ni avec sefi_readiness().';

revoke all on function public.pecplus_readiness(uuid) from public, anon;
grant execute on function public.pecplus_readiness(uuid) to authenticated, service_role;
