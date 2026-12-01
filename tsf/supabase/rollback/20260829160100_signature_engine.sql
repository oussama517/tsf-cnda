-- Rollback de 20260829160100_signature_engine.
-- Retire les RPC de signature et ramène le contrôle de complétude à sa forme
-- précédente, sans `code` ni `severity`. Aucune donnée n'est détruite.
--
-- b2_invoice_readiness(), validate_invoice() et b2_invoice_payload() sont
-- ensuite restaurées en rejouant 20260829140000_cnda_conformity.sql.

drop function if exists public.sign_invoice_as_carrier(uuid, uuid, text, timestamptz);
drop function if exists public.attest_transport(uuid, text, date, uuid, boolean, boolean);
drop function if exists public.register_signature_asset(public.signature_asset_kind, text, bigint);
drop function if exists public.b2_invoice_readiness(uuid);
