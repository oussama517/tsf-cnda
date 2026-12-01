-- =============================================================================
-- Rollback de 20260916200000_tests_non_chiffres_demandes
--
-- Rend au paramètre sa valeur et sa source de 20260914090000 : les tests du
-- § 6.9.2 redeviennent non demandés, et leur aperçu non prêt. Les traces
-- d'exécution déjà consignées restent : elles ne s'effacent jamais.
-- =============================================================================

insert into public.gie_campaign_parameters (cle, valeur, source) values
  ('tests_non_chiffres_demandes', 'non',
   'VALID-PTV-001 v1.06 § 6.9.2 : préparés seulement si l''interlocuteur Validation les demande')
on conflict (cle) do update set valeur = excluded.valeur, source = excluded.source;
