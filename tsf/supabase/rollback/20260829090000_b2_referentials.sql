-- Rollback de 20260829090000_b2_referentials.
-- ATTENTION : DÉTRUIT DES DONNÉES. Supprime les référentiels assurés,
-- prescripteurs, conducteurs, véhicules et le barème conventionnel.
-- À n'appliquer qu'après 20260829090100, qui référence ces tables.

drop table if exists public.company_tariffs cascade;
drop table if exists public.vehicles        cascade;
drop table if exists public.drivers         cascade;
drop table if exists public.prescribers     cascade;
drop table if exists public.insureds        cascade;

drop function if exists app.guard_nir();

-- Les types ne sont retirés qu'une fois leurs dernières colonnes disparues :
-- le rollback de 20260829090100 doit donc précéder celui-ci.
drop type if exists public.invoice_document_kind;
drop type if exists public.structure_identifier_kind;
drop type if exists public.invoice_advance_waiver;
drop type if exists public.invoice_forfait_kind;
drop type if exists public.invoice_line_code;
drop type if exists public.transport_surcharge;
drop type if exists public.transport_direction;

-- `btree_gist` n'est pas supprimée : d'autres objets pourraient en dépendre,
-- et son maintien est sans effet de bord.
