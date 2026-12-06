#!/usr/bin/env bash
# Read-only post-deployment verification of PR #309 database changes.
# Safe to execute more than once. No migrations, writes, or order contents.
set -Eeuo pipefail
umask 077
container="${PITACCO_DB_CONTAINER:-supabase-db}"
docker inspect "$container" -f '{{.State.Running}}' | grep -qx true
docker exec -i "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -P pager=off <<'SQL'
do $verify$
declare
  complete text;
  status_fn text;
  trg record;
begin
  if pg_catalog.current_database() <> 'postgres' then
    raise exception 'Unexpected database';
  end if;
  if pg_catalog.to_regprocedure('public.pitacco_driver_complete_without_code(uuid)') is null
     or pg_catalog.to_regprocedure('public.pitacco_driver_cardapio_no_code_eligible(uuid)') is null
     or pg_catalog.to_regprocedure('public.pitacco_driver_ifood_completion_status(uuid)') is null
  then raise exception 'One or more PR309 RPCs are missing'; end if;
  select pg_catalog.pg_get_functiondef(
   'public.pitacco_driver_complete_without_code(uuid)'::pg_catalog.regprocedure) into complete;
  if pg_catalog.strpos(complete,'public.public_checkouts checkout')=0
     or pg_catalog.strpos(complete,'purchase.source')=0
     or pg_catalog.strpos(complete,'pitacco_private.direct_delivery_confirmations')=0
  then raise exception 'Digital-menu-only delivery guard or audit missing'; end if;
  select pg_catalog.pg_get_functiondef(
   'public.pitacco_driver_ifood_completion_status(uuid)'::pg_catalog.regprocedure)
   into status_fn;
  if pg_catalog.strpos(status_fn,'pitacco_courier_session_ready')=0
     or pg_catalog.strpos(status_fn,'ifood_events')=0
     or pg_catalog.strpos(status_fn,'done_at is not null')=0
  then raise exception 'Authenticated official iFood terminal proof missing'; end if;
  if pg_catalog.has_function_privilege('anon',
      'public.pitacco_driver_complete_without_code(uuid)','EXECUTE')
     or pg_catalog.has_function_privilege('anon',
      'public.pitacco_driver_cardapio_no_code_eligible(uuid)','EXECUTE')
     or pg_catalog.has_function_privilege('anon',
      'public.pitacco_driver_ifood_completion_status(uuid)','EXECUTE')
  then raise exception 'Anonymous role can access restricted courier RPC'; end if;
  if not pg_catalog.has_function_privilege('authenticated',
      'public.pitacco_driver_ifood_completion_status(uuid)','EXECUTE')
  then raise exception 'Authenticated couriers cannot read official status'; end if;
  select t.tgenabled,pg_catalog.pg_get_triggerdef(t.oid)
    into trg from pg_catalog.pg_trigger t
  where t.tgrelid='public.orders'::pg_catalog.regclass
    and t.tgname='pitacco_ifood_terminal_order_receipt_sync'
    and not t.tgisinternal;
  if not found or trg.tgenabled not in ('O','A')
     or pg_catalog.strpos(trg.pg_get_triggerdef,'sync_ifood_courier_from_order_receipt')=0
  then raise exception 'iFood terminal order trigger absent/disabled'; end if;
  raise notice 'PASS PR309: digital-only PIN exception, official iFood terminal status, grants and trigger';
end $verify$;
SQL
echo "POSTDEPLOY VERIFY PASS — no production changes made"
