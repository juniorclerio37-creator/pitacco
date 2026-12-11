-- Upgrade the already installed sandbox queue. Reuse the existing store-wide
-- acceptance_settings row. Never fabricate a merchant identity for automatic work.
-- No pilot is enabled or setting changed by applying this file.
begin;
alter table pitacco_private.food99_preparation_requests alter column actor_id drop not null;
alter table pitacco_private.food99_action_journal alter column actor_id drop not null;
alter table pitacco_private.food99_preparation_requests add constraint food99_auto_confirm_only check(actor_id is not null or action='confirm');
alter table pitacco_private.food99_action_journal add constraint food99_auto_journal_confirm_only check(actor_id is not null or action='confirm');

create or replace function pitacco_private.food99_auto_policy(p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $policy$
 select exists(select 1 from public.acceptance_settings a where a.store_id=p_store and a.source='99food' and a.enabled and a.mode='automatic')
 and exists(select 1 from pitacco_private.food99_preparation_pilots p where p.store_id=p_store and p.enabled)
$policy$;
revoke all on function pitacco_private.food99_auto_policy(uuid) from public,anon,authenticated,service_role;

-- Only fresh, webhook-admitted, unreserved sandbox orders. No backfill of
-- older manually imported orders or automatic retry of an ambiguous action.
create or replace function pitacco_private.food99_enqueue_automatic(p_store uuid)
returns uuid language plpgsql security invoker set search_path='' as $enqueue$
declare o public.orders%rowtype; r uuid;
begin
 if not pitacco_private.food99_auto_policy(p_store)
 or pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then return null;end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_intake_results i on i.store_id=p.store_id and i.order_id=p.id and i.disposition='admitted'
 where p.store_id=p_store and p.source='99food' and p.status='pending' and p.preparation_status='preparing'
 and p.created_at>=clock_timestamp()-interval '120 seconds' and i.processed_at>=clock_timestamp()-interval '120 seconds'
 and p.scheduled_for is null and p.request_id is not null
 and p.receipt->'provider_status'='100'::jsonb and p.receipt->'provider_sandbox'='true'::jsonb
 and p.receipt->'is_test'='true'::jsonb and p.receipt->'test'='true'::jsonb
 and p.receipt->>'environment'='sandbox' and p.receipt->>'logistics'='loja'
 and p.receipt->>'provider_admission_origin'='authenticated_webhook'
 and not exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=p.id and q.action='confirm')
 and not exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=p.id)
 order by p.created_at,p.id limit 1 for update of p skip locked;
 if not found or not pitacco_private.food99_auto_policy(p_store) then return null;end if;
 insert into pitacco_private.food99_preparation_requests(store_id,order_id,actor_id,action)
 values(p_store,o.id,null,'confirm') on conflict(order_id,action) do nothing returning id into r;
 return r;
end $enqueue$;
revoke all on function pitacco_private.food99_enqueue_automatic(uuid) from public,anon,authenticated,service_role;

-- Explicit system provenance: only an authorized, currently claimed auto
-- request may reserve a null-actor confirm action. Merchant actions unchanged.
create or replace function pitacco_private.food99_auto_journal_guard()
returns trigger language plpgsql security invoker set search_path='' as $guard$
begin
 if new.actor_id is not null then return new;end if;
 if new.action is distinct from 'confirm' or new.expected_status is distinct from 100
 or not pitacco_private.food99_auto_policy(new.store_id)
 or not exists(select 1 from pitacco_private.food99_preparation_requests r
 where r.order_id=new.order_id and r.store_id=new.store_id and r.action='confirm' and r.actor_id is null and r.state='claimed')
 then raise exception '99FOOD_AUTOMATIC_NOT_AUTHORIZED' using errcode='42501';end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_auto_journal_guard() from public,anon,authenticated,service_role;
create trigger food99_auto_journal_guard before insert on pitacco_private.food99_action_journal
 for each row execute function pitacco_private.food99_auto_journal_guard();

-- Patch exact installed function definitions, refusing unknown revisions.
do $upgrade$
declare d text; anchor text;
begin
 d:=pg_get_functiondef('pitacco_private.food99_reserve_action(uuid,uuid,uuid,text,uuid,text,integer)'::regprocedure);
 anchor:='if p_actor is null or p_request is null';
 if strpos(d,anchor)=0 then raise exception '99FOOD_RESERVE_ANCHOR_MISSING';end if;
 execute replace(d,anchor,'if (p_actor is null and p_action is distinct from ''confirm'') or p_request is null');
 d:=pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure);
 anchor:='where store_id=p_store and state=''queued''';
 if strpos(d,anchor)=0 then raise exception '99FOOD_CLAIM_ANCHOR_MISSING';end if;
 execute replace(d,anchor,anchor||' and (actor_id is not null or (pitacco_private.food99_auto_policy(p_store) and created_at>=clock_timestamp()-interval ''120 seconds''))');
 d:=pg_get_functiondef('pitacco_private.food99_finish_preparation(uuid,text)'::regprocedure);
 anchor:='j.actor_id=r.actor_id';
 if strpos(d,anchor)=0 then raise exception '99FOOD_FINISH_ANCHOR_MISSING';end if;
 execute replace(d,anchor,'j.actor_id is not distinct from r.actor_id');
 d:=pg_get_functiondef('public.pitacco_99food_request_preparation(uuid,text)'::regprocedure);
 anchor:='if found then return jsonb_build_object(''status'',req.state);end if;';
 if strpos(d,anchor)=0 then raise exception '99FOOD_MANUAL_ANCHOR_MISSING';end if;
 -- A queued but not claimed automatic request can be taken over by a
 -- manager after switching to manual; no second request is created.
 execute replace(d,anchor,'if found then
  if req.state=''queued'' and req.actor_id is null and p_action=''confirm'' and not pitacco_private.food99_auto_policy(o.store_id) then
   update pitacco_private.food99_preparation_requests set actor_id=a where id=req.id and state=''queued'' and actor_id is null returning * into req;
   if not found then return jsonb_build_object(''status'',''claimed'');end if;
  end if;
  return jsonb_build_object(''status'',req.state);end if;');
 d:=pg_get_functiondef('pitacco_private.food99_commit_preparation(uuid,integer)'::regprocedure);
 anchor:='''journal_id'',j.id,''provider_status'',p_status';
 if strpos(d,anchor)=0 then raise exception '99FOOD_AUDIT_ANCHOR_MISSING';end if;
 execute replace(d,anchor,anchor||',''request_origin'',case when j.actor_id is null then ''automatic'' else ''manual'' end');
end $upgrade$;
commit;
