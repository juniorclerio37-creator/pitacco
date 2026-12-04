-- Staged configuration only. Saving a policy never invokes a delivery provider.
begin;
create table if not exists pitacco_private.integration_delivery_recovery_policy(
 store_id uuid primary key references public.stores(id) on delete cascade,
 max_wait_minutes integer not null default 10 check(max_wait_minutes in (5,10,15,20)),
 fallback_mode text not null default 'manual' check(fallback_mode in ('manual','partner','own')),
 max_fee_cents integer check(max_fee_cents between 1 and 100000),
 sound_enabled boolean not null default true,
 revision bigint not null default 1,
 updated_at timestamptz not null default now(),
 check((fallback_mode='partner' and max_fee_cents is not null) or (fallback_mode<>'partner' and max_fee_cents is null))
);
alter table pitacco_private.integration_delivery_recovery_policy enable row level security;
revoke all on pitacco_private.integration_delivery_recovery_policy from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_delivery_recovery_policy_audit(
 id uuid primary key default gen_random_uuid(),store_id uuid not null references public.stores(id) on delete cascade,
 actor uuid not null,revision bigint not null,settings jsonb not null,created_at timestamptz not null default now(),
 unique(store_id,revision)
);
alter table pitacco_private.integration_delivery_recovery_policy_audit enable row level security;
revoke all on pitacco_private.integration_delivery_recovery_policy_audit from public,anon,authenticated,service_role;
create or replace function public.pitacco_merchant_delivery_recovery_policy(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare p pitacco_private.integration_delivery_recovery_policy%rowtype;
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into p from pitacco_private.integration_delivery_recovery_policy where store_id=p_store;
 if not found then return jsonb_build_object('max_wait_minutes',10,'fallback_mode','manual','max_fee_cents',null,'sound_enabled',true,'revision',0,'operational',false);end if;
 return jsonb_build_object('max_wait_minutes',p.max_wait_minutes,'fallback_mode',p.fallback_mode,'max_fee_cents',p.max_fee_cents,'sound_enabled',p.sound_enabled,'revision',p.revision,'operational',false);
end $f$;
create or replace function public.pitacco_merchant_delivery_recovery_save(p_store uuid,p_revision bigint,p_wait integer,p_mode text,p_fee integer,p_sound boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare current_revision bigint; result jsonb;
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_revision is null or p_revision<0 or p_wait is null or p_wait not in (5,10,15,20) or p_mode is null or p_mode not in ('manual','partner','own') or p_sound is null or (p_mode='partner' and (p_fee is null or p_fee not between 1 and 100000)) or (p_mode<>'partner' and p_fee is not null) then raise exception 'Configuração inválida' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-recovery-policy:'||p_store::text,0));
 select revision into current_revision from pitacco_private.integration_delivery_recovery_policy where store_id=p_store;
 if coalesce(current_revision,0)<>p_revision then raise exception 'Configuração alterada, atualize antes de salvar' using errcode='40001';end if;
 insert into pitacco_private.integration_delivery_recovery_policy(store_id,max_wait_minutes,fallback_mode,max_fee_cents,sound_enabled,revision)
 values(p_store,p_wait,p_mode,p_fee,p_sound,p_revision+1)
 on conflict(store_id) do update set max_wait_minutes=excluded.max_wait_minutes,fallback_mode=excluded.fallback_mode,max_fee_cents=excluded.max_fee_cents,sound_enabled=excluded.sound_enabled,revision=excluded.revision,updated_at=now();
 result:=public.pitacco_merchant_delivery_recovery_policy(p_store);
 insert into pitacco_private.integration_delivery_recovery_policy_audit(store_id,actor,revision,settings) values(p_store,auth.uid(),p_revision+1,result);
 return result;
end $f$;
revoke all on function public.pitacco_merchant_delivery_recovery_policy(uuid),public.pitacco_merchant_delivery_recovery_save(uuid,bigint,integer,text,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_delivery_recovery_policy(uuid),public.pitacco_merchant_delivery_recovery_save(uuid,bigint,integer,text,integer,boolean) to authenticated;
commit;
