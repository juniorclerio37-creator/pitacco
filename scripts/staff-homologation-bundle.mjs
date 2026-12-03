// Generate a rollback-only SQL rehearsal, never apply a migration or connect to a database.
import {readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';
export const staffOverlays=[
  "device-print-independent.sql",
  "staff-access-proposals.sql",
  "staff-kitchen-access.sql",
  "staff-invitations.sql",
  "staff-orders-only-scope.sql",
  "staff-order-modifiers.sql",
  "staff-cash-pickup.sql",
  "staff-counter-anonymous.sql",
  "staff-counter-external-payments.sql",
  "shared-pos-anonymous-counter.sql",
  "waiter-shared-pos.sql",
  "local-service-foundation.sql",
  "local-service-launch.sql",
  "local-service-overview.sql",
  "local-service-close.sql",
  "local-service-priced-close.sql",
  "local-service-history.sql",
  "local-service-optional-service-fee.sql",
  "pos-identified-counter.sql",
  "local-service-cashier-guard.sql"
];
const guard=`\\set ON_ERROR_STOP on
begin;
set local lock_timeout='5s';
set local statement_timeout='120s';
do $rehearsal$
begin
 if current_database()<>'pitacco_staff_homolog' then raise exception 'Database must be pitacco_staff_homolog (isolated)';end if;
 if current_setting('server_version_num')::int/10000<>17 then raise exception 'PostgreSQL 17 required';end if;
 if to_regclass('pitacco_private.flex_rate_history') is null
 or to_regprocedure('pitacco_private.flex_cycle_rate(uuid,date,integer)') is null then raise exception 'Installed Flex baseline required';end if;
 if to_regclass('pitacco_private.staff_access_proposals') is not null
 or to_regclass('pitacco_private.staff_access_bindings') is not null
 or to_regclass('pitacco_private.local_service_settings') is not null
 or to_regclass('pitacco_private.local_service_tabs') is not null
 or to_regclass('pitacco_private.local_service_receipt_authorizations') is not null
 or to_regclass('pitacco_private.device_print_routes') is not null then raise exception 'Existing staging overlays: inspect before rehearsal';end if;
 if exists(select 1 from public.orders) or exists(select 1 from public.stores) or exists(select 1 from auth.users) then
  raise exception 'Rehearsal database must contain no real or fixture store, order or user records';
 end if;
end $rehearsal$;
`;
export function stripTransaction(sql,name){
 const lines=sql.replace(/\r\n/g,'\n').split('\n');
 const start=lines.findIndex(l=>/^begin;\s*$/i.test(l.trim()));
 const ends=lines.map((l,i)=>/^commit;\s*$/i.test(l.trim())?i:-1).filter(i=>i>=0);
 if(start<0||ends.length!==1||ends[0]<=start||lines.slice(ends[0]+1).some(l=>l.trim()&&!l.trim().startsWith('--')))throw Error('Invalid single transaction: '+name);
 if(lines.slice(0,start).some(l=>l.trim()&&!l.trim().startsWith('--'))||lines.slice(start+1,ends[0]).some(l=>/^(begin|commit|rollback);\s*$/i.test(l.trim())||l.trimStart().startsWith(String.fromCharCode(92))))throw Error('Unexpected transaction or psql command: '+name);
 return [...lines.slice(0,start),...lines.slice(start+1,ends[0])].join('\n');
}
export function buildRehearsal(){
 const sections=staffOverlays.map(name=>'\n-- Overlay: '+name+'\n'+stripTransaction(readFileSync(new URL('../docs/sql/'+name,import.meta.url),'utf8'),name));
 return guard+sections.join('\n')+`
do $verify$
begin
 if to_regclass('pitacco_private.staff_access_bindings') is null or to_regclass('pitacco_private.local_service_receipt_authorizations') is null or to_regclass('pitacco_private.device_print_routes') is null then raise exception 'Missing staged modules';end if;
 if has_table_privilege('authenticated','pitacco_private.staff_access_bindings','select') or has_table_privilege('authenticated','pitacco_private.device_print_routes','insert') or has_table_privilege('authenticated','pitacco_private.local_service_receipt_authorizations','insert') then raise exception 'Unsafe direct table permission';end if;
 if to_regprocedure('pitacco_private.flex_cycle_rate(uuid,date,integer)') is null then raise exception 'Flex rate resolver missing';end if;
end $verify$;
select 'PASS: overlays parsed and permission checks passed; rollback only' as rehearsal;
rollback;
`;
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)process.stdout.write(buildRehearsal());
