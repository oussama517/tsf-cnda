-- =============================================================================
-- 20260916200000_tests_non_chiffres_demandes
-- Les deux tests non chiffrés du § 6.9.2 de VALID-PTV-001 v1.06 se jouent.
-- Rollback : supabase/rollback/20260916200000_tests_non_chiffres_demandes.sql
--
-- POURQUOI
--
-- Ils étaient conditionnels : « préparés seulement si l'interlocuteur
-- Validation les demande ». Le 15/09/2026, le service Validation a laissé la
-- main à HK INVEST : « Je vous laisse envoyer les flux que vous désirez et
-- juste m'informer que le flux a été envoyé et de m'indiquer ses
-- caractéristiques. » Le 16/09/2026, HK INVEST décide de jouer les tests 8 et 9.
--
-- Rien dans ETS-DT-001 v01.52.00 ne l'interdit pour un « autres PS » : son
-- annexe 1 ne rend pas le code 4020 « Flux non chiffré » applicable aux flux
-- IRIS (IR), et le plan en attend l'acceptation.
--
-- Seul le paramètre change : le contrôle `test_demande` de
-- gie_campaign_checks() le lit déjà. Aucune autre donnée n'est touchée.
-- =============================================================================

insert into public.gie_campaign_parameters (cle, valeur, source) values
  ('tests_non_chiffres_demandes', 'oui',
   'Service Validation du GIE, 15/09/2026 : « Je vous laisse envoyer les flux que vous désirez et juste m''informer que le flux a été envoyé et de m''indiquer ses caractéristiques » ; décision HK INVEST du 16/09/2026 de jouer les tests § 6.9.2.1 et § 6.9.2.2. ETS-DT-001 v01.52.00 annexe 1 : le 4020 « Flux non chiffré » ne s''applique pas aux flux IR')
on conflict (cle) do update set valeur = excluded.valeur, source = excluded.source;
