-- Staged only. A returning Windows must not cause a second device to claim
-- work. Drain Android's already claimed jobs; leave new pending jobs for
-- explicit transfer. No automatic takeover or silent retransmission.
begin;
create or replace function pitacco_private.windows_print_priority_active(p_store uuid)
returns boolean language sql volatile security definer set search_path='' as $priority$
 select exists(select 1 from public.pitacco_windows_presence p where p.store_id=p_store and p.last_seen_at>=clock_timestamp()-interval '90 seconds');
$priority$;
revoke all on function pitacco_private.windows_print_priority_active(uuid) from public,anon,authenticated,service_role;

do $patch$
declare d text; a text;
begin
 d:=pg_get_functiondef('public.claim_print_jobs(uuid,uuid)'::regprocedure);
 a:='and (v_platform<>''android'' or j.created_at>=v_bound_at)'||E'\n  order by j.created_at,j.id for update skip locked';
 if strpos(d,a)=0 then raise exception 'Print claim anchor changed';end if;
 d:=replace(d,a,'and (v_platform<>''android'' or (j.created_at>=v_bound_at and not pitacco_private.windows_print_priority_active(p_store)))'||E'\n  order by j.created_at,j.id for update skip locked');
 execute d;
 -- The status RPC is informational; retain existing compatibility fields.
 d:=pg_get_functiondef('public.pitacco_windows_connection(uuid)'::regprocedure);
 a:='''printer_computer_bound'',bound_id is not null,';
 if strpos(d,a)=0 then raise exception 'Windows status anchor changed';end if;
 d:=replace(d,a,a||E'\n  '||'''print_device_platform'',(select p.platform from public.print_devices p where p.store_id=p_store),');
 execute d;
end $patch$;
notify pgrst,'reload schema';
commit;
