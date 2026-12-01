-- =============================================================================
-- 20260917090000_numero_certification
-- Le numéro de certification attribué par le GIE remplace TESTTSF dans
-- l'en-tête X-SV_CHIFFREMENT.
-- Rollback : supabase/rollback/20260917090000_numero_certification.sql
--
-- CE QUE LE GIE A RÉPONDU (17/09/2026)
--
-- Le service Validation confirme les flux 013 à 016 et écrit : « Afin de
-- terminer la validation des tests, voici votre N° de certification qui devra
-- être renseigné dans l'entête SMTP : HKIN#TSF#1.40#L#1.0.0. Suite à l'envoi
-- d'un dernier flux valide avec ce numéro, je vous transmettrais votre
-- certificat de test. »
--
-- C'est l'étape 5 d'ETS-DT-001 § 6.3.1.1 : « le GIE SESAM-Vitale attribue un
-- identifiant à l'éditeur ». TESTTSF ne valait que pour la campagne.
--
-- CE QUE CELA CHANGE
--
--   1. La contrainte de forme de companies.gie_encryption_software_id,
--      posée le 03/09/2026 sans format documenté, n'admettait ni « # » ni
--      rien d'autre que [A-Za-z0-9._-]. Le numéro officiel en porte quatre :
--      « # » entre dans l'alphabet. Espaces, deux-points et fins de ligne
--      restent refusés — ils casseraient l'en-tête SMTP.
--   2. Le paramètre de campagne identifiant_logiciel_chiffrement prend le
--      numéro, avec sa source.
--
-- La société de campagne le reçoit en rejouant
-- gie_campaign_configure_company(), qui lit ce paramètre : aucune donnée de
-- société n'est modifiée ici. La société CNDA n'est pas concernée.
-- =============================================================================

alter table public.companies
  drop constraint if exists companies_gie_encryption_software_id;
alter table public.companies
  add constraint companies_gie_encryption_software_id
  check (gie_encryption_software_id = ''
         or gie_encryption_software_id ~ '^[A-Za-z0-9._#-]{1,64}$');

insert into public.gie_campaign_parameters (cle, valeur, source) values
  ('identifiant_logiciel_chiffrement', 'HKIN#TSF#1.40#L#1.0.0',
   'Service Validation du GIE (Cyril THOMAS), 17/09/2026 : « voici votre N° de certification qui devra être renseigné dans l''entête SMTP : HKIN#TSF#1.40#L#1.0.0 » ; remplace TESTTSF, suivi d''un dernier flux valide avec ce numéro')
on conflict (cle) do update set valeur = excluded.valeur, source = excluded.source;
