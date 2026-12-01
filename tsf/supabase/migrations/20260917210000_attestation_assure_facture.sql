-- =============================================================================
-- 20260917210000_attestation_assure_facture
-- L'attestation de l'assuré, au niveau de la facture, par une fonction.
-- Rollback : supabase/rollback/20260917210000_attestation_assure_facture.sql
--
-- CE QUI MANQUAIT
--
-- `b2_invoice_readiness` réclame deux choses que rien n'exposait :
--
--   * `invoice.attestation_place_missing` — le lieu et la date du « Fait à /
--     Le » de l'assuré, distincts de ceux de l'entreprise (§ écart n° 3) ;
--   * `invoice.insured_signature_missing` — la signature de l'assuré, ou la
--     case « impossibilité de signer » cochée.
--
-- Les colonnes existent depuis 20260829160000, mais seul le jeu de
-- démonstration les remplissait, en SQL. Une facture saisie dans
-- l'application ne pouvait donc jamais être validée : le contrôle restait
-- bloquant sans aucun geste possible pour le lever. C'est ce trou que cette
-- fonction ferme, sans toucher au moteur B2 : elle n'écrit que des données
-- d'attestation, et ne calcule rien.
--
-- POURQUOI UNE FONCTION PLUTÔT QU'UN UPDATE DEPUIS L'APPLICATION
--
-- Les mêmes garde-fous que la signature du transporteur : une facture validée
-- est immuable, un tracé ne vaut que s'il appartient à la société, et signer
-- tout en déclarant l'impossibilité de signer est contradictoire.
-- =============================================================================

create or replace function public.sign_invoice_as_insured(
  p_invoice_id           uuid,
  p_signature_asset_id   uuid    default null,
  p_signature_impossible boolean default false,
  p_place                text    default null,
  p_attested_on          date    default null
)
returns public.invoices
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_invoice public.invoices;
  v_asset   public.signature_assets;
  v_place   text;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;
  if v_invoice.validated_at is not null then
    raise exception 'a validated invoice is immutable'
      using errcode = '23514', hint = 'invoice_frozen';
  end if;

  if p_signature_impossible and p_signature_asset_id is not null then
    raise exception 'a signature cannot be both impossible and provided'
      using errcode = '23514', hint = 'contradictory_signature';
  end if;
  if not p_signature_impossible and p_signature_asset_id is null then
    raise exception 'an insured signature or the impossibility is required'
      using errcode = '22023', hint = 'missing_insured_signature';
  end if;

  if p_signature_asset_id is not null then
    select * into v_asset from public.signature_assets a where a.id = p_signature_asset_id;
    if not found then
      raise exception 'signature asset not found'
        using errcode = 'P0002', hint = 'signature_not_found';
    end if;
    if v_asset.kind <> 'attestation_patient' then
      raise exception 'this asset is not an insured attestation'
        using errcode = '23514', hint = 'wrong_signature_kind';
    end if;
  end if;

  -- Le lieu de l'attestation de l'assuré est le sien : il ne se déduit pas de
  -- la ville de signature de l'entreprise, que le formulaire imprime ailleurs.
  v_place := nullif(btrim(coalesce(p_place, v_invoice.attestation_city, '')), '');
  if v_place is null then
    raise exception 'an attestation city is required'
      using errcode = '22023', hint = 'missing_attestation_city';
  end if;

  update public.invoices i
     set attestation_city           = v_place,
         attestation_on             = coalesce(p_attested_on, i.attestation_on,
                                               (now() at time zone 'Europe/Paris')::date),
         insured_signature_asset_id = p_signature_asset_id,
         signature_impossible       = p_signature_impossible
   where i.id = p_invoice_id
  returning * into v_invoice;

  return v_invoice;
end
$$;

comment on function public.sign_invoice_as_insured(uuid, uuid, boolean, text, date) is
  'Attestation de l''assuré portée par la facture : lieu, date, et signature ou impossibilité de signer. Mêmes garde-fous que la signature du transporteur ; une facture validée reste immuable.';

revoke all on function public.sign_invoice_as_insured(uuid, uuid, boolean, text, date) from public, anon;
grant execute on function public.sign_invoice_as_insured(uuid, uuid, boolean, text, date) to authenticated, service_role;
