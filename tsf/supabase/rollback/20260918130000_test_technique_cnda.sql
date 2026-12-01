-- Rollback de 20260918130000_test_technique_cnda.
--
-- Rétablit app.assert_accepted_attempt_recordable telle que l'avait laissée
-- 20260918090000_envoi_journalisable_avant_remise — recopiée à l'identique
-- ci-dessous — et retire les fonctions du test technique. Aucune table ni
-- donnée n'avait été touchée : une tentative de test technique déjà consignée
-- reste en place, et son lot reste « envoyé ».
--
-- À accompagner du redéploiement de la fonction de transport d'avant : la
-- route /test-technique appelle des fonctions qui auront disparu, et refuse
-- alors tout — rien ne part, ce qui est l'état sûr.

create or replace function app.assert_accepted_attempt_recordable(
  p_company     uuid,
  p_batch_id    uuid,
  p_file_sha256 text,
  p_transport   public.transmission_transport,
  p_subject     text,
  p_encrypted   boolean
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_blocking integer;
  v_company  public.companies;
begin
  -- ANTI-DOUBLON : le Frontal ne doit pas recevoir deux fois le même lot, et
  -- son rang ne peut pas resservir avant 160 jours. Une reprise passe par
  -- `repackage_batch()`, qui fabrique un lot neuf.
  if exists (
    select 1 from public.transmissions t
    where t.batch_id = p_batch_id
      and t.status = 'accepte'
      and t.content_sha256 = p_file_sha256
  ) then
    raise exception 'this file has already been transmitted'
      using errcode = '23505', hint = 'already_transmitted';
  end if;

  select count(*) into v_blocking
  from public.b2_file_preflight(p_batch_id) where severity = 'error';
  if v_blocking > 0 then
    raise exception 'the B2 file does not pass its preflight checks'
      using errcode = '23514', hint = 'preflight_failed';
  end if;

  -- Un envoi réel accepté sans sujet mémorisé serait un envoi dont aucun
  -- retour ne se rattacherait. L'export manuel et le simulateur en sont
  -- dispensés : le premier ne construit pas de message SMTP, le second
  -- n'éprouve que le cycle.
  if p_transport = 'smtp_cnda' and btrim(coalesce(p_subject, '')) = '' then
    raise exception 'a real transmission must carry its SMTP subject'
      using errcode = '23514', hint = 'smtp_subject_required';
  end if;

  -- ETS-DT-001 § 4.1.6.1 : « L'identifiant du logiciel de chiffrement doit
  -- figurer dans l'en-tête SMTP ». Il est attribué par le GIE à l'issue des
  -- tests (§ 6.3.1.1). Tant qu'il ne l'est pas, un envoi chiffré partirait sans
  -- lui — et rien n'empêcherait qu'une valeur plausible soit saisie un soir de
  -- campagne pour « débloquer » un test, puis parte en production.
  --
  -- Un flux NON chiffré ne porte pas cet en-tête. En recette CNDA — mode test,
  -- agrément générique TESTCNDA0100 —, le volet technique Taxi rev2 § 1.2.5 le
  -- dispense de chiffrement : il n'y a alors aucun identifiant à exiger.
  select c.* into v_company from public.companies c where c.id = p_company;
  if p_transport = 'smtp_cnda'
     and v_company.gie_encryption_software_id = ''
     and not (
       not p_encrypted
       and v_company.b2_test_mode
       and v_company.b2_agreement_number = 'TESTCNDA0100'
     ) then
    raise exception 'the GIE encryption software identifier has not been assigned yet'
      using errcode = '23514', hint = 'encryption_id_unassigned';
  end if;
end
$$;

drop function if exists public.record_technical_test_attempt(uuid, public.transmission_attempt_status, text, text, text, text, jsonb);
drop function if exists public.check_technical_test_sendable(uuid, text);
drop function if exists app.assert_technical_test_allowed(uuid, uuid, text);
drop function if exists app.technical_test_key_prefix();
