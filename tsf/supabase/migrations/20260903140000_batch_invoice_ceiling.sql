-- =============================================================================
-- 20260903140000_batch_invoice_ceiling
-- Un lot ne peut pas porter plus de 999 factures, et le dit avant de produire
-- un fichier faux.
-- Rollback : supabase/rollback/20260903140000_batch_invoice_ceiling.sql
--
-- CE QUI SE PASSAIT AU-DELÀ DE 999
--
-- ETS-DT-003 v02.20 [0611] : « Un lot de facture ne peut comporter plus de 999
-- factures. Lorsque le nombre de factures d'un même lot dépasse 999, le système
-- de facturation doit créer autant de lots de 999 factures que nécessaire. »
--
-- La zone « nombre de factures » du type 6 fait trois caractères. `app.b2_set()`
-- tronque à la longueur de la zone — c'est la bonne décision, un champ trop long
-- décalerait tout l'enregistrement — mais un lot de mille factures se serait
-- donc déclaré à cent.
--
-- Le contrôle avant envoi rattrapait la conséquence : `file.declared_invoice_count`
-- compare le pied de lot au nombre réel de types 2 et refuse le fichier.
-- L'échec était donc BRUYANT, jamais silencieux, et rien de faux ne serait
-- parti. Mais il survenait à la toute fin, et son message parlait d'un écart de
-- comptage sans nommer la cause.
--
-- Le plafond est désormais posé là où la règle le met : à la constitution du
-- lot. Le message nomme la règle et dit quoi faire.
--
-- ET LES 999 LOTS PAR FICHIER ?
--
-- ETS-DT-003 § 3.2 les plafonne aussi. Notre modèle produit un fichier par lot —
-- `transmission_files` porte `unique (batch_id)` — de sorte que ce second
-- plafond ne peut pas être dépassé. Il le deviendra le jour où le regroupement
-- par destinataire sera implémenté ; la contrainte se posera alors au même
-- endroit que celle-ci.
-- =============================================================================

create or replace function app.guard_batch_invoice_ceiling()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from public.transmission_batch_invoices bi
  where bi.batch_id = new.batch_id;

  if v_count >= 999 then
    raise exception 'a batch cannot carry more than 999 invoices'
      using errcode = '23514',
            hint = 'batch_invoice_ceiling',
            detail = 'ETS-DT-003 [0611] : au-delà de 999 factures, le système doit créer autant de lots de 999 que nécessaire. La zone « nombre de factures » du type 6 ne compte que trois caractères.';
  end if;

  return new;
end
$$;

comment on function app.guard_batch_invoice_ceiling() is
  'Refuse la 1000e facture d''un lot. Le plafond vient d''ETS-DT-003 [0611] et de la largeur de la zone du type 6 ; le refus se produit à la constitution du lot, et non au contrôle du fichier produit.';

drop trigger if exists transmission_batch_invoices_ceiling
  on public.transmission_batch_invoices;
create trigger transmission_batch_invoices_ceiling
  before insert on public.transmission_batch_invoices
  for each row execute function app.guard_batch_invoice_ceiling();
