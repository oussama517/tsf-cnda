-- =============================================================================
-- Rollback de 20260917090000_numero_certification
--
-- Rend TESTTSF au paramètre de campagne, avec sa source du 14/09/2026, puis
-- la contrainte de forme d'origine. Une société de campagne qui porterait déjà
-- le numéro de certification revient d'abord à TESTTSF : sans cela, la
-- contrainte d'origine, qui refuse « # », ne pourrait pas être reposée.
-- =============================================================================

insert into public.gie_campaign_parameters (cle, valeur, source) values
  ('identifiant_logiciel_chiffrement', 'TESTTSF',
   'Réponse officielle du service Validation du GIE, 14/09/2026 : X-SV_CHIFFREMENT = TESTTSF pour la campagne de validation ; remplacé par le numéro de production seulement après réussite de la campagne')
on conflict (cle) do update set valeur = excluded.valeur, source = excluded.source;

update public.companies
   set gie_encryption_software_id = 'TESTTSF', updated_at = now()
 where gie_encryption_software_id = 'HKIN#TSF#1.40#L#1.0.0'
   and coalesce(b2_settings ->> 'campagne', '') = 'VALID-PTV-001 v1.06';

alter table public.companies
  drop constraint if exists companies_gie_encryption_software_id;
alter table public.companies
  add constraint companies_gie_encryption_software_id
  check (gie_encryption_software_id = ''
         or gie_encryption_software_id ~ '^[A-Za-z0-9._-]{1,64}$');
