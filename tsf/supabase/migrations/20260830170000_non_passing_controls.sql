-- =============================================================================
-- 20260830170000_non_passing_controls
-- Les trois cas non passants du cahier de test échouent, et le disent en clair.
-- Rollback : supabase/rollback/20260830170000_non_passing_controls.sql
--
-- CE QUE LE CNDA ATTEND
--
-- « Pour tous les cas non passants, aucun flux de facturation n'est attendu.
--   Fournir les explications sur les contrôles mis en place par le logiciel et
--   fournir, le cas échéant, les copies d'écran des messages d'erreur affichés
--   à l'utilisateur. »
--
-- Le refus ne suffit donc pas : il doit être MOTIVÉ, en français, à l'écran.
--
-- OÙ EN ÉTAIT LE LOGICIEL, CAS PAR CAS
--
--   NP 03 — DÉJÀ COUVERT. `transport.shared_refusal_conflict` refuse deux
--           patients sur un trajet dont le partage est refusé, avec un message
--           lisible. Rien à faire.
--
--   NP 02 — DÉJÀ INTERDIT, MAIS MUET. La contrainte
--           `invoices_shared_refusal_excludes_advance_waiver`, posée par
--           20260829140000, rend l'état impossible à enregistrer. C'est le bon
--           niveau — un invariant, pas un contrôle — mais une violation de
--           CHECK remonte à l'application sous la forme « new row for relation
--           "invoices" violates check constraint … », que personne ne peut
--           joindre à un dossier de conformité. Un contrôle ajouté dans
--           `b2_invoice_readiness` aurait été DU CODE MORT : l'état qu'il
--           cherche ne peut pas exister en base. On pose donc un trigger, qui
--           s'exécute avant la contrainte et porte un `hint` que l'application
--           traduit en français.
--
--   NP 01 — PASSAIT. Aucun contrôle ne regardait l'enchaînement des trajets.
--           Un flux serait parti. C'est le seul ajout à `b2_invoice_readiness`.
--
-- POURQUOI LA FONCTION DE COMPLÉTUDE RÉAPPARAÎT EN ENTIER
--
-- `create or replace` exige le corps complet. Le reste est identique à
-- 20260829160100, au bloc de chaînage près.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- NP 02 — le tiers payant se donne CONTRE l'acceptation du transport partagé.
--
-- Le cahier de test le nomme « TIERS PAYANT CONTRE TRP partagé » (§ 4.1), et le
-- formulaire 606b l'écrit mot pour mot : « L'assuré(e) refuse le transport
-- partagé et paie directement le transporteur SANS dispense d'avance de frais ».
--
-- Le cahier oppose deux à deux ses propres cas : 17, 18 et 19 refusent le
-- partage ET sont hors tiers payant — ils passent. NP 02 refuse le partage tout
-- en réclamant « TP AMO SEUL » — il ne doit pas passer.
--
-- Le trigger précède la contrainte de vérification : c'est son message, et non
-- celui de PostgreSQL, que l'utilisateur voit. Le texte français vit côté
-- application, qui le résout depuis le `hint` — même contrat que partout
-- ailleurs dans ce schéma.
-- ---------------------------------------------------------------------------
create or replace function app.guard_shared_refusal()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.shared_transport_refused
     and not (new.advance_waiver = 'aucune' and new.direct_payment) then
    raise exception 'a refused shared transport forbids any advance waiver'
      using errcode = '23514', hint = 'shared_refusal_excludes_third_party';
  end if;
  return new;
end
$$;

comment on function app.guard_shared_refusal() is
  'Cas NP 02 du cahier de test CNDA : refuser le transport partagé fait tomber le tiers payant. Double la contrainte invoices_shared_refusal_excludes_advance_waiver d''un message exploitable par l''interface.';

drop trigger if exists invoices_guard_shared_refusal on public.invoices;
create trigger invoices_guard_shared_refusal
  before insert or update of shared_transport_refused, advance_waiver, direct_payment
  on public.invoices
  for each row execute function app.guard_shared_refusal();

-- ---------------------------------------------------------------------------
-- NP 01 — l'enchaînement des trajets d'une même journée.
-- ---------------------------------------------------------------------------
create or replace function public.b2_invoice_readiness(p_invoice_id uuid)
returns table (
  code          text,
  source_module text,
  source_id     uuid,
  field_key     text,
  message       text,
  severity      text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_invoice      public.invoices;
  v_company      public.companies;
  v_patient      public.patients;
  v_insured      public.insureds;
  v_prescription public.prescriptions;
  v_prescriber   public.prescribers;
  v_ids          uuid[];
  v_job          public.transport_jobs;
  v_vehicle      public.vehicles;
  v_att          public.transport_attestations;
  v_line_count   integer;
  v_refused      integer;
  v_chain        record;
  v_total        integer;
begin
  select * into v_invoice from public.invoices i where i.id = p_invoice_id;
  if not found then
    raise exception 'invoice not found'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_invoice.kind = 'libre' then
    return;
  end if;

  select * into v_company from public.companies c where c.id = v_invoice.company_id;

  if coalesce(btrim(v_company.am_number), '') = '' then
    return query select 'company.am_number_missing', 'company', v_company.id,
      'company.am_number', 'Numéro AM de l''entreprise absent', 'error';
  end if;

  v_ids := app.invoice_transport_ids(p_invoice_id);
  if cardinality(v_ids) = 0 then
    return query select 'invoice.no_transport', 'invoice', v_invoice.id,
      'invoice.transports', 'Aucun transport rattaché à la facture', 'error';
    return;
  end if;

  -- Le cahier des charges consolidé plafonne une facture à 36 trajets, un par
  -- enregistrement 4U.
  if cardinality(v_ids) > 36 then
    return query select 'invoice.too_many_transports', 'invoice', v_invoice.id,
      'invoice.transports', 'Une facture ne peut porter plus de 36 trajets', 'error';
  end if;

  for v_job in
    select * from public.transport_jobs j
    where j.id = any (v_ids) order by j.scheduled_at
  loop
    if v_job.departure_at is null then
      return query select 'transport.departure_missing', 'transport', v_job.id,
        'transport.departure_at', 'Heure réelle de départ absente', 'error';
    end if;
    if v_job.arrival_at is null then
      return query select 'transport.arrival_missing', 'transport', v_job.id,
        'transport.arrival_at', 'Heure d''arrivée absente', 'error';
    end if;
    if v_job.direction is null then
      return query select 'transport.direction_missing', 'transport', v_job.id,
        'transport.direction', 'Sens du trajet (aller ou retour) non précisé', 'error';
    end if;
    if v_job.origin_insee is null or v_job.destination_insee is null then
      return query select 'transport.insee_missing', 'transport', v_job.id,
        'transport.insee', 'Code INSEE de départ ou d''arrivée absent', 'error';
    end if;
    if v_job.distance_km is null then
      return query select 'transport.distance_missing', 'transport', v_job.id,
        'transport.distance_km', 'Distance parcourue non renseignée', 'error';
    end if;
    if v_job.driver_id is null then
      return query select 'transport.driver_missing', 'transport', v_job.id,
        'transport.driver_id', 'Conducteur non affecté', 'error';
    end if;

    if v_invoice.shared_transport_refused and v_job.passenger_count > 1 then
      return query select 'transport.shared_refusal_conflict', 'transport', v_job.id,
        'transport.passenger_count',
        'Le transport partagé est refusé : un seul patient est admis sur ce trajet', 'error';
    end if;

    if v_job.vehicle_id is null then
      return query select 'transport.vehicle_missing', 'transport', v_job.id,
        'transport.vehicle_id', 'Véhicule non affecté', 'error';
    else
      select * into v_vehicle from public.vehicles v where v.id = v_job.vehicle_id;
      if coalesce(btrim(v_vehicle.ads_number), '') = '' then
        return query select 'vehicle.ads_missing', 'vehicle', v_vehicle.id,
          'vehicle.ads_number', 'Numéro ADS du véhicule absent', 'error';
      end if;
      if coalesce(btrim(v_vehicle.ads_local_organisme), '') = '' then
        return query select 'vehicle.ads_organisme_missing', 'vehicle', v_vehicle.id,
          'vehicle.ads_local_organisme',
          'Organisme local d''AM de l''ADS absent : le barème applicable est indéterminé', 'error';
      end if;
    end if;

    -- ÉCART N° 1 : l'attestation est recueillie à la fin de CHAQUE transport.
    select * into v_att
    from public.transport_attestations a where a.transport_job_id = v_job.id;

    if not found then
      return query select 'transport.attestation_missing', 'transport', v_job.id,
        'transport.attestation',
        'Attestation de fin de transport non recueillie', 'error';
    else
      if v_att.attested_on is null or coalesce(btrim(v_att.place), '') = '' then
        return query select 'transport.attestation_incomplete', 'transport', v_job.id,
          'transport.attestation_place',
          'Lieu ou date de l''attestation de fin de transport absent', 'error';
      end if;
      if not v_att.signature_impossible and v_att.signature_asset_id is null then
        return query select 'transport.attestation_unsigned', 'transport', v_job.id,
          'transport.attestation_signature',
          'Attestation ni signée ni marquée comme impossible à signer', 'error';
      end if;
    end if;
  end loop;

  -- ÉCART N° 4 : le refus du transport partagé est déclaré par trajet, et le
  -- cahier des charges consolidé impose de scinder une série qui mêle trajets
  -- acceptés et refusés. La facture doit donc être homogène.
  select count(*) filter (where a.shared_transport_refused), count(*)
    into v_refused, v_total
  from public.transport_attestations a
  where a.transport_job_id = any (v_ids);

  if v_refused > 0 and v_refused < v_total then
    return query select 'invoice.mixed_shared_refusal', 'invoice', v_invoice.id,
      'invoice.shared_transport_refused',
      'Certains trajets refusent le transport partagé et d''autres non : scindez la facture', 'error';
  elsif v_total > 0 and (v_refused = v_total) <> v_invoice.shared_transport_refused then
    return query select 'invoice.shared_refusal_mismatch', 'invoice', v_invoice.id,
      'invoice.shared_transport_refused',
      'Le refus du transport partagé de la facture ne correspond pas à celui des trajets', 'error';
  end if;

  -- CAS NON PASSANT NP 01 — deux trajets d'une même journée doivent s'enchaîner.
  --
  -- Le patient déposé quelque part y est repris : le départ d'un trajet est
  -- l'arrivée du précédent, quand les deux tombent le même jour.
  --
  -- CETTE LECTURE VIENT DES CAS PASSANTS, ET NON D'UNE SUPPOSITION. Tous les
  -- cas multi-trajets du cahier s'enchaînent dans la journée — le cas 15 fait
  -- Bourgoin puis Valence puis retour à Bourgoin le 01/07, le cas 16 alterne
  -- Grenoble et Lyon les 14 et 15/07. Le cas NP 01, lui, dépose le patient à
  -- Valence à 11 h 16 et le reprend à Grenoble à 17 h le même jour, sans que
  -- rien n'explique le trajet intermédiaire.
  --
  -- La contrainte ne vaut QUE dans la journée : les cas 19 et 22 répètent le
  -- même trajet à une ou deux semaines d'intervalle, et sont passants.
  --
  -- Le motif exact reste à confronter au § 2.4.1 du cahier des charges
  -- éditeurs ; le message énonce donc le FAIT CONSTATÉ, et non une clause.
  for v_chain in
    select j.id,
           j.origin_insee,
           coalesce(j.departure_at, j.scheduled_at) as started_at,
           lag(j.destination_insee) over w as previous_arrival
    from public.transport_jobs j
    where j.id = any (v_ids)
    window w as (
      partition by (coalesce(j.departure_at, j.scheduled_at)
                    at time zone coalesce(v_company.timezone, 'Europe/Paris'))::date
      order by coalesce(j.departure_at, j.scheduled_at)
    )
  loop
    if v_chain.previous_arrival is not null
       and v_chain.origin_insee is not null
       and v_chain.origin_insee <> v_chain.previous_arrival then
      return query select 'transport.chain_broken', 'transport', v_chain.id,
        'transport.origin_insee',
        format(
          'Trajets du %s incohérents : celui de %s part de la commune %s alors que le précédent a déposé le patient à %s.',
          to_char(v_chain.started_at at time zone coalesce(v_company.timezone, 'Europe/Paris'), 'DD/MM/YYYY'),
          to_char(v_chain.started_at at time zone coalesce(v_company.timezone, 'Europe/Paris'), 'HH24"h"MI'),
          v_chain.origin_insee, v_chain.previous_arrival
        ), 'error';
    end if;
  end loop;

  select p.* into v_patient
  from public.patients p
  join public.transport_jobs j on j.patient_id = p.id
  where j.id = v_ids[1];

  if v_patient.id is null then
    return query select 'invoice.patient_missing', 'invoice', v_invoice.id,
      'invoice.patient', 'Bénéficiaire introuvable pour ce transport', 'error';
  else
    if v_patient.birth_date is null then
      return query select 'patient.birth_date_missing', 'patient', v_patient.id,
        'patient.birth_date', 'Date de naissance du bénéficiaire absente', 'error';
    end if;

    if v_patient.insured_id is null then
      if v_patient.nir is null then
        return query select 'patient.nir_missing', 'patient', v_patient.id,
          'patient.nir', 'Numéro d''immatriculation du bénéficiaire absent', 'error';
      end if;
    else
      select * into v_insured from public.insureds s where s.id = v_patient.insured_id;
      if v_insured.nir is null then
        return query select 'insured.nir_missing', 'insured', v_insured.id,
          'insured.nir', 'Numéro d''immatriculation de l''assuré absent', 'error';
      end if;
    end if;

    if v_patient.third_party_accident and v_patient.third_party_accident_on is null then
      return query select 'patient.accident_date_missing', 'patient', v_patient.id,
        'patient.third_party_accident_on',
        'Date de l''accident causé par un tiers absente', 'error';
    end if;

    if coalesce(btrim(v_patient.address), '') = '' then
      return query select 'patient.address_missing', 'patient', v_patient.id,
        'patient.address',
        'Adresse postale du bénéficiaire absente', 'warning';
    end if;
  end if;

  select * into v_prescription
  from public.prescriptions pr
  where pr.transport_job_id = any (v_ids)
  order by pr.issued_on desc
  limit 1;

  if v_prescription.id is null then
    return query select 'invoice.prescription_missing', 'invoice', v_invoice.id,
      'invoice.prescription', 'Aucune prescription rattachée aux transports facturés', 'error';
  else
    if v_prescription.prescriber_id is null then
      return query select 'prescription.prescriber_missing', 'prescription', v_prescription.id,
        'prescription.prescriber_id', 'Prescripteur non identifié', 'error';
    else
      select * into v_prescriber
      from public.prescribers pb where pb.id = v_prescription.prescriber_id;
      if coalesce(btrim(v_prescriber.am_number), '') = ''
         and coalesce(btrim(v_prescriber.rpps), '') = '' then
        return query select 'prescriber.identifier_missing', 'prescriber', v_prescriber.id,
          'prescriber.identifier', 'Le prescripteur n''a ni numéro AM ni RPPS', 'error';
      end if;
    end if;
    if v_prescription.coverage_rate is null then
      return query select 'prescription.coverage_rate_missing', 'prescription', v_prescription.id,
        'prescription.coverage_rate', 'Taux de prise en charge absent', 'error';
    end if;
  end if;

  select count(*) into v_line_count
  from public.invoice_lines l where l.invoice_id = p_invoice_id;

  if v_line_count = 0 then
    return query select 'invoice.no_pricing_line', 'invoice', v_invoice.id,
      'invoice.lines', 'Aucune ligne de tarification', 'error';
  end if;

  if v_invoice.forfait_kind is null then
    return query select 'invoice.forfait_missing', 'invoice', v_invoice.id,
      'invoice.forfait_kind', 'Type de forfait (FX1 ou FX2) non choisi', 'error';
  end if;

  -- ÉCART N° 2 : la signature du transporteur est manuelle et propre à cette
  -- facture. Le cachet permanent de la société ne la remplace pas.
  if v_invoice.company_signature_asset_id is null then
    return query select 'invoice.carrier_signature_missing', 'invoice', v_invoice.id,
      'invoice.company_signature',
      'Signature du transporteur non recueillie pour cette facture', 'error';
  end if;

  -- ÉCART N° 3 : le formulaire imprime deux « Fait à / Le ». Celui de
  -- l'attestation de l'assuré est distinct de celui de l'entreprise.
  if coalesce(btrim(v_invoice.attestation_city), '') = '' or v_invoice.attestation_on is null then
    return query select 'invoice.attestation_place_missing', 'invoice', v_invoice.id,
      'invoice.attestation_city',
      'Lieu ou date de l''attestation de l''assuré absent', 'error';
  end if;

  if not v_invoice.signature_impossible
     and v_invoice.insured_signature_asset_id is null
     and coalesce(btrim(v_invoice.insured_signature_path), '') = '' then
    return query select 'invoice.insured_signature_missing', 'invoice', v_invoice.id,
      'invoice.insured_signature',
      'Signature de l''assuré absente et impossibilité de signer non cochée', 'error';
  end if;

  return;
end
$$;

revoke all on function public.b2_invoice_readiness(uuid) from public, anon;
grant execute on function public.b2_invoice_readiness(uuid) to authenticated, service_role;

comment on function public.b2_invoice_readiness(uuid) is
  'Contrôles de complétude ET de cohérence d''une facture 606b. Les cas non passants NP 01 (chaînage des trajets du jour) et NP 03 (partage refusé avec plusieurs patients) y échouent avec un message lisible ; NP 02 est refusé plus tôt, par app.guard_shared_refusal().';
