-- =============================================================================
-- Rollback de 20260925100000_entete_lot_norme_b2_juin_2007
-- Rétablit les valeurs d'en-tête antérieures (« à confirmer ») et retire la
-- constante ajoutée. À n'utiliser qu'en cas de régression : ces valeurs
-- faisaient écarter le flux par le central du CNDA.
-- =============================================================================

update public.b2_field_constants
   set value = 'B2', source = 'Lecture à confirmer', confirmed = false
 where record_type = '000' and field_key = 'norme';

update public.b2_field_constants
   set source = 'ETS-DT-003 v02.20 [00066] : version de norme B2', confirmed = true
 where record_type = '000' and field_key = 'version_norme';

update public.b2_field_constants
   set value = '01', source = 'Lecture à confirmer', confirmed = false
 where record_type = '1' and field_key = 'version_norme_utilisee';

update public.b2_field_constants
   set value = 'B2', source = 'Lecture à confirmer', confirmed = false
 where record_type = '1' and field_key = 'code_norme';

update public.b2_field_constants
   set value = '1', source = 'Lecture à confirmer', confirmed = false
 where record_type = '1' and field_key = 'top_certification';

update public.b2_field_constants
   set value = 'E', source = 'Norme B2 juin 2007, type 1 : euro', confirmed = true
 where record_type = '1' and field_key = 'unite_monetaire';

delete from public.b2_field_constants
 where record_type = '1' and field_key = 'numero_version_norme';
