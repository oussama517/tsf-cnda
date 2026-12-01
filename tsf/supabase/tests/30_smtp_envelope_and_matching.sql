\echo '-- 30 : enveloppe SMTP, mémorisation et rapprochement par In-Reply-To'

-- ---------------------------------------------------------------------------
-- POURQUOI CE TEST
--
-- Le sujet du message SMTP n'est pas un libellé : c'est la clé de rapprochement
-- de toute la chaîne retour. Les avis de non-remise le citent (ETS-DT-001
-- § 3.3), le frontal le renvoie en In-Reply-To (§ 4.1.1), et il n'existe aucun
-- ARL pour les « autres PS » qui viendrait compenser un sujet mal formé.
--
-- Ce test vérifie donc trois choses distinctes : que le sujet se compose selon
-- le profil, que l'enveloppe émise est mémorisée, et qu'un retour se rattache
-- par le chemin documenté plutôt que par une heuristique.
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  c_job constant uuid := 'af000000-0000-0000-0000-000000000001';
  c_inv constant uuid := 'af000000-0000-0000-0000-000000000002';
  c_bat constant uuid := 'af000000-0000-0000-0000-000000000003';
  v_comp uuid; v_pat uuid; v_car uuid; v_drv uuid; v_fund uuid;
  v_env  record;
  v_env2 record;
  v_try  public.transmissions;
  v_ret  public.return_files;
  v_cls  record;
  v_head text;
begin
  select id into v_comp from public.companies limit 1;
  select id into v_pat  from public.patients where first_name = 'CINQUANTB';
  select id into v_car  from public.vehicles where registration = 'AD-001-EF';
  select id into v_drv  from public.drivers limit 1;
  select id into v_fund from public.health_funds limit 1;

  insert into public.transport_jobs (
    id, company_id, patient_id, transport_type, status,
    origin_address, destination_address, scheduled_at,
    departure_at, arrival_at, direction, origin_insee, destination_insee,
    distance_km, driver_id, vehicle_id, passenger_count
  ) values (
    c_job, v_comp, v_pat, 'taxi', 'termine', 'Grenoble', 'Bourgoin-Jallieu',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 10:00' at time zone 'Europe/Paris',
    timestamp '2025-07-01 11:07' at time zone 'Europe/Paris',
    'aller', '38185', '38053', 68, v_drv, v_car, 1
  );
  insert into public.prescriptions (
    id, company_id, patient_id, transport_job_id, number, issued_on,
    prescriber_id, coverage_rate, health_fund_id
  ) values (
    gen_random_uuid(), v_comp, v_pat, c_job, 'P-T30-001', date '2025-07-01',
    (select id from public.prescribers limit 1), 65, v_fund
  );
  insert into public.invoices (
    id, company_id, number, kind, status, title, amount_cents,
    issued_on, forfait_kind, coverage_rate, advance_waiver
  ) values (
    c_inv, v_comp, 'F-T30-0001', 'transport', 'brouillon',
    'Enveloppe SMTP', 0, date '2025-07-01', 'fx1', 65, 'partielle'
  );
  insert into public.invoice_transports
    (invoice_id, transport_job_id, company_id, leg_position, invoice_status)
  values (c_inv, c_job, v_comp, 1, 'brouillon');
  insert into public.invoice_lines
    (invoice_id, company_id, code, base_cents, organisme_cents, amc_cents, insured_cents)
  select c_inv, v_comp, c.code, c.base_cents, c.organisme_cents, c.amc_cents, c.insured_cents
  from public.compute_invoice_pricing(c_inv) c;

  insert into public.transmission_batches (id, company_id, number, status)
  values (c_bat, v_comp, 'LOT-2026-730', 'prepare');
  insert into public.transmission_batch_invoices (batch_id, invoice_id, company_id, batch_status)
  values (c_bat, c_inv, v_comp, 'prepare');
  perform public.build_b2_file(c_bat);

  -- === Le sujet suit le profil « autres PS » ==============================
  select * into v_env from public.b2_smtp_envelope(c_bat);

  assert v_env.subject ~ '^IR/[0-9]+/[0-9]{19}/[0-9]{5}$',
    format('Sujet non conforme au profil IR : « %s ».', v_env.subject);

  -- Quatre segments, pas cinq : « vvvvvv » est inexistant pour les flux IR.
  assert array_length(string_to_array(v_env.subject, '/'), 1) = 4,
    format('Le sujet doit comporter quatre segments, « %s » en a %s. Le champ « vvvvvv » des cliniques n''existe pas pour les flux IR.',
           v_env.subject, array_length(string_to_array(v_env.subject, '/'), 1));

  assert split_part(v_env.subject, '/', 1) = 'IR',
    'Le premier segment annonce un flux IRIS/B2 émis par un « autres PS ».';

  -- « exercice » est identique au champ émetteur du type 000, sur 14 chiffres :
  -- le frontal de Validation a rejeté « 992521013 » en 1062 le 15/09/2026.
  assert split_part(v_env.subject, '/', 2) = '00000992521013',
    format('L''exercice doit valoir le numéro émetteur sur 14 chiffres, 00000992521013, obtenu « %s ».',
           split_part(v_env.subject, '/', 2));
  assert split_part(v_env.subject, '/', 2)
       = btrim(app.b2_get((select content from public.b2_flow(c_bat) where record_type = '000'),
                          '000', 'numero_emetteur')),
    'L''exercice du sujet et le numéro émetteur du type 000 doivent être la même valeur.';

  -- « compostage » : AAAAMMJJHHMMSSxxxxx, dix-neuf chiffres.
  assert length(v_env.compostage) = 19 and v_env.compostage ~ '^[0-9]{19}$',
    format('Compostage attendu sur dix-neuf chiffres, obtenu « %s ».', v_env.compostage);
  assert substring(v_env.compostage from 1 for 4) = to_char(clock_timestamp() at time zone 'UTC', 'YYYY'),
    'Le compostage commence par l''horodatage du message.';

  -- « nnnnn » : nombre de factures, cadré à droite.
  assert split_part(v_env.subject, '/', 4) = '00001',
    format('Le lot porte une facture : le sujet doit finir par 00001, obtenu « %s ».',
           split_part(v_env.subject, '/', 4));
  assert v_env.invoice_count = 1, 'Le lot de ce test porte une facture.';

  -- === Deux messages ne partagent jamais un compostage ====================
  select * into v_env2 from public.b2_smtp_envelope(c_bat);
  assert v_env.compostage <> v_env2.compostage,
    'Deux appels doivent produire deux compostages : « le champ compostage doit être différent des messages SMTP précédents ».';

  -- === La description de contenu sépare la recette du réel ================
  --
  -- ETS-DT-001 § 6.3.2 : les messages de test ne diffèrent des flux réels QUE
  -- par ce champ. La société de recette est en mode test.
  assert v_env.is_test, 'La société de recette CNDA est en mode test.';
  assert v_env.content_description = 'IRISTEST/B2',
    format('En mode test, la description de contenu vaut IRISTEST/B2, obtenu « %s ».',
           v_env.content_description);
  assert v_env.content_description not like '%/Z',
    'Aucune compression n''étant appliquée, le suffixe /Z ne doit pas être annoncé : le déclarer à tort vaut un message de service 1031.';

  -- === L'adresse AMO se dérive du fichier =================================
  assert v_env.recipient_address = '01348@348.01.rss.fr',
    format('Adresse AMO attendue 01348@348.01.rss.fr, obtenue « %s ».',
           v_env.recipient_address);

  -- === Un envoi réel accepté sans sujet est refusé ========================
  --
  -- Il produirait un lot dont aucun retour ne se rattacherait. L'assertion vient
  -- AVANT la tentative acceptée : une fois le lot transmis, c'est le garde-fou
  -- anti-doublon qui répondrait, et le test ne prouverait plus rien.
  assert test.raises(format($q$select public.record_transmission_attempt(
      '%s', 'smtp_cnda', 'accepte', 'x', '', '', 'cle-30-sans-sujet')$q$, c_bat),
    'smtp_subject_required'),
    'Une transmission SMTP réelle acceptée doit porter son sujet.';

  -- === L'enveloppe émise est mémorisée ====================================
  v_try := public.record_transmission_attempt(
    c_bat, 'manuel', 'accepte', 'file-2026-730', '', '', 'cle-30-a',
    v_env.subject, '<msg-30-a@tsf.local>',
    jsonb_build_object('Subject', v_env.subject,
                       'Content-Description', v_env.content_description,
                       'To', v_env.recipient_address));

  assert v_try.smtp_subject = v_env.subject,
    'Le sujet réellement émis doit être conservé.';
  assert v_try.compostage = v_env.compostage,
    'Le compostage se déduit du sujet, il ne se ressaisit pas.';
  assert v_try.smtp_message_id = '<msg-30-a@tsf.local>',
    'Le Message-ID émis doit être conservé.';
  assert v_try.smtp_headers ->> 'Content-Description' = 'IRISTEST/B2',
    'L''en-tête complet doit être conservé — ETS-DT-001 § 3.3.';
  assert v_try.smtp_headers ->> 'To' = '01348@348.01.rss.fr',
    'Le destinataire réel fait partie de l''en-tête mémorisé.';

  -- === Un sujet mal formé ne passe pas ====================================
  assert test.raises(format($q$select public.record_transmission_attempt(
      '%s', 'manuel', 'erreur', '', 'RESEAU', 'coupure', '', 'sujet libre')$q$, c_bat),
    'smtp_subject_malformed'),
    'Un sujet qui ne suit pas le profil « autres PS » doit être refusé.';

  assert test.raises(format($q$select public.record_transmission_attempt(
      '%s', 'manuel', 'erreur', '', 'RESEAU', 'coupure', '',
      'IR/992521013/2026/00001')$q$, c_bat),
    'smtp_subject_malformed'),
    'Un compostage qui n''est pas sur dix-neuf chiffres doit être refusé.';

  -- === Le rapprochement suit le chemin documenté ==========================
  --
  -- Le message de service porte notre sujet en In-Reply-To. Son contenu n'a
  -- volontairement RIEN d'un fichier B2 : c'est un message MIME, et c'est
  -- exactement le cas que l'ancienne heuristique ne savait pas traiter.
  select * into v_cls from public.classify_return_file(
    'message-service-2111.txt',
    'Le fichier a été rejeté par le serveur Frontal.',
    v_env.subject);

  assert v_cls.batch_id = c_bat,
    'Un retour citant notre sujet en In-Reply-To doit être rattaché à son lot.';
  assert v_cls.confidence like 'In-Reply-To%',
    format('Le rattachement doit se dire obtenu par In-Reply-To, obtenu « %s ».', v_cls.confidence);
  assert v_cls.rationale like '%§ 3.3%',
    'Le motif doit citer la règle appliquée.';

  -- Sans In-Reply-To, ce même contenu ne se rattache à rien : la preuve que
  -- c'est bien le nouveau chemin qui a fonctionné, et non l'ancien.
  select * into v_cls from public.classify_return_file(
    'message-service-2111.txt',
    'Le fichier a été rejeté par le serveur Frontal.',
    '');
  assert v_cls.batch_id is null,
    'Sans In-Reply-To, un message MIME sans en-tête B2 ne doit se rattacher à rien.';

  -- Un In-Reply-To inconnu se signale, il ne se devine pas.
  select * into v_cls from public.classify_return_file(
    'message-service-2111.txt', 'Contenu quelconque.',
    'IR/992521013/2026010112000000001/00001');
  assert v_cls.batch_id is null,
    'Un sujet qu''aucune transmission ne porte ne doit rattacher à rien.';
  assert v_cls.rationale like '%aucune transmission%',
    'Le motif doit dire que le sujet cité est inconnu.';

  -- === L'import conserve l'en-tête et rattache ============================
  v_ret := public.import_return_file(
    'RSP-531-lot730.txt',
    'RSP NOEMIE 531 — paiement des prestations liquidées.',
    null, '', v_env.subject,
    jsonb_build_object('In-Reply-To', v_env.subject, 'From', '01348@348.01.rss.fr'));

  assert v_ret.batch_id = c_bat,
    'Le retour importé doit être rattaché au lot que son In-Reply-To désigne.';
  assert v_ret.invoice_id = c_inv,
    'Le lot ne portant qu''une facture, le retour lui est rattaché.';
  assert v_ret.in_reply_to = v_env.subject,
    'Le sujet cité est conservé tel quel.';
  assert v_ret.smtp_headers ->> 'From' = '01348@348.01.rss.fr',
    'L''en-tête du retour est conservé au même titre que celui de l''aller.';
  assert v_ret.reference = '531',
    'La référence 531 vaut paiement pour le périmètre CNDA Taxi.';
  assert not v_ret.parsed,
    'Le retour est conservé sans être analysé : les positions NOEMIE-PS ne sont pas connues.';

  -- === L'idempotence n'a pas bougé ========================================
  assert (public.import_return_file(
            'RSP-531-lot730.txt',
            'RSP NOEMIE 531 — paiement des prestations liquidées.',
            null, '', v_env.subject)).id = v_ret.id,
    'Relever deux fois le même retour ne doit pas en créer un second.';
end
$$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- Deux messages d'une même société ne peuvent pas partager un compostage.
--
-- L'unicité est imposée par un index, pas par la seule bonne volonté du
-- générateur : c'est ce qui la rend vraie même si deux workers tirent en même
-- temps.
--
-- Ce bloc ne prend PAS le rôle `authenticated` : celui-ci n'a que le `select`
-- sur le journal, et se heurterait au privilège avant d'atteindre l'index. Ce
-- qui est éprouvé ici est la contrainte de table, pas la barrière de privilège
-- — cette dernière l'est ailleurs.
-- ---------------------------------------------------------------------------
begin;
do $login$ begin perform test.login('c1000000-0000-0000-0000-000000000001'); end $login$;

do $$
declare
  v_comp uuid;
  v_bat  uuid := gen_random_uuid();
  v_sub  text := 'IR/992521013/2026010112000000001/00001';
begin
  select id into v_comp from public.companies limit 1;
  insert into public.transmission_batches (id, company_id, number, status)
  values (v_bat, v_comp, 'LOT-2026-731', 'prepare');

  -- On écrit directement dans le journal : la fonction refuserait faute de
  -- fichier produit, or ce qui est éprouvé ici est la contrainte de table.
  insert into public.transmissions
    (company_id, batch_id, transport, attempt_number, status, content_sha256,
     error_message, compostage, smtp_subject)
  values (v_comp, v_bat, 'manuel', 1, 'erreur', repeat('a', 64),
          'coupure', '2026010112000000001', v_sub);

  assert test.raises(format($q$insert into public.transmissions
    (company_id, batch_id, transport, attempt_number, status, content_sha256,
     error_message, compostage, smtp_subject)
    values ('%s', '%s', 'manuel', 2, 'erreur', repeat('b', 64),
            'coupure', '2026010112000000001', '%s')$q$, v_comp, v_bat, v_sub)),
    'Deux tentatives d''une même société ne peuvent pas partager un compostage.';
end
$$;

rollback;

\echo '   ok'
