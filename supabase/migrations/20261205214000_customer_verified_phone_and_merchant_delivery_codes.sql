-- Login por telefone + senha local, SEM SMS/OTP.
-- Cadastro inicial requer prova de um pedido: link secreto de acompanhamento
-- ainda válido, ou sessão do aparelho com pedido previamente vinculado.
-- O número de telefone, sozinho, NUNCA autentica nem revela pedidos.
create table if not exists pitacco_private.customer_password_accounts (
 store_id uuid not null references public.stores(id) on delete cascade,
 phone text not null check (phone ~ '^[0-9]{10,11}$'),
 password_hash text not null,
 failed_count integer not null default 0,
 locked_until timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 primary key (store_id,phone)
);
alter table pitacco_private.customer_password_accounts enable row level security;
revoke all on pitacco_private.customer_password_accounts from public,anon,authenticated;

create table if not exists pitacco_private.customer_password_sessions (
 store_id uuid not null references public.stores(id) on delete cascade,
 session_hash text not null,
 phone text not null check (phone ~ '^[0-9]{10,11}$'),
 expires_at timestamptz not null,
 created_at timestamptz not null default now(),
 primary key (store_id,session_hash),
 foreign key (store_id,phone) references pitacco_private.customer_password_accounts(store_id,phone)
   on delete cascade
);
create index if not exists pitacco_customer_password_session_exp_idx
 on pitacco_private.customer_password_sessions(expires_at);
alter table pitacco_private.customer_password_sessions enable row level security;
revoke all on pitacco_private.customer_password_sessions from public,anon,authenticated;

create or replace function public.pitacco_customer_phone_access(
 p_slug text,p_phone text default null,p_password text default null,
 p_action text default 'resume',p_session uuid default null,
 p_device text default null,p_tracking uuid default null
)
returns jsonb
language plpgsql security definer set search_path=''
as $login$
declare
 sid uuid;
 v_phone text;
 pwd text:=coalesce(p_password,'');
 digest text;
 a pitacco_private.customer_password_accounts%rowtype;
 s pitacco_private.customer_password_sessions%rowtype;
 session_uuid uuid;
 linked boolean:=false;
 result_orders jsonb;
begin
 select store_id into sid from public.public_menu_settings
 where slug=p_slug and enabled limit 1;
 if sid is null then return jsonb_build_object('active',false,'error','Cardápio indisponível');end if;

 if p_action='logout' then
  if p_session is not null then
   delete from pitacco_private.customer_password_sessions
   where store_id=sid and session_hash=encode(sha256(convert_to(p_session::text,'UTF8')),'hex');
  end if;
  return jsonb_build_object('active',false);
 end if;

 if p_action='resume' then
  if p_session is null then return jsonb_build_object('active',false);end if;
  select * into s from pitacco_private.customer_password_sessions
  where store_id=sid
    and session_hash=encode(sha256(convert_to(p_session::text,'UTF8')),'hex')
    and expires_at>now() limit 1;
  if not found then return jsonb_build_object('active',false);end if;
  v_phone:=s.phone;
 elsif p_action in ('login','register') then
  v_phone:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g');
  if length(v_phone) in (12,13) and left(v_phone,2)='55' then
   v_phone:=substr(v_phone,3);
  end if;
  if v_phone !~ '^[0-9]{10,11}$' then
   return jsonb_build_object('active',false,'error','Informe um celular válido com DDD');
  end if;
  if length(pwd)<8 or octet_length(pwd)>72 then
   return jsonb_build_object('active',false,'error','A senha precisa ter entre 8 e 72 bytes');
  end if;
  perform pg_advisory_xact_lock(hashtextextended(sid::text||':'||v_phone,0));
  select * into a from pitacco_private.customer_password_accounts
  where store_id=sid and phone=v_phone for update;
  if p_action='register' then
   if found then return jsonb_build_object('active',false,'error','Este telefone já possui senha. Entre com a senha cadastrada.');end if;
   if p_tracking is not null then
    select exists(
     select 1 from public.public_checkouts c
     join public.orders o on o.id=c.order_id and o.store_id=sid
     where c.store_id=sid and c.tracking_token=p_tracking
       and c.expires_at>now() and o.source='proprio'
       and regexp_replace(coalesce(c.phone,c.payload->>'phone',''),'[^0-9]','','g')
         in (v_phone,'55'||v_phone)
    ) into linked;
   end if;
   if not linked and coalesce(p_device,'') ~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' then
    digest:=encode(sha256(convert_to(p_device,'UTF8')),'hex');
    select exists(
     select 1 from pitacco_private.customer_device_sessions ds
     join pitacco_private.customer_device_orders l
       on l.store_id=ds.store_id and l.device_hash=ds.device_hash
     join public.public_checkouts c
       on c.order_id=l.order_id and c.store_id=l.store_id
     where ds.store_id=sid and ds.device_hash=digest
       and ds.revoked_at is null and ds.expires_at>now()
       and ds.phone=v_phone
       and regexp_replace(coalesce(c.phone,c.payload->>'phone',''),'[^0-9]','','g')
         in (v_phone,'55'||v_phone)
    ) into linked;
   end if;
   if not linked then
    return jsonb_build_object('active',false,'error',
      'Para criar sua senha, use o aparelho com um pedido anterior ou seu link de acompanhamento válido.');
   end if;
   insert into pitacco_private.customer_password_accounts(store_id,phone,password_hash)
   values(sid,v_phone,extensions.crypt(pwd,extensions.gen_salt('bf',12)))
   on conflict do nothing;
   if not found then
    return jsonb_build_object('active',false,'error','Esta conta já possui senha.');
   end if;
  else
   if not found then
    return jsonb_build_object('active',false,'error','Telefone ou senha incorretos.');
   end if;
   if a.locked_until is not null and a.locked_until>now() then
    return jsonb_build_object('active',false,'error','Muitas tentativas. Aguarde 15 minutos.');
   end if;
   if extensions.crypt(pwd,a.password_hash) is distinct from a.password_hash then
    update pitacco_private.customer_password_accounts
    set failed_count=case when a.failed_count>=4 then 0 else a.failed_count+1 end,
     locked_until=case when a.failed_count>=4 then now()+interval '15 minutes' else null end
    where store_id=sid and phone=v_phone;
    return jsonb_build_object('active',false,'error','Telefone ou senha incorretos.');
   end if;
   update pitacco_private.customer_password_accounts
   set failed_count=0,locked_until=null,updated_at=now()
   where store_id=sid and phone=v_phone;
  end if;
  session_uuid:=gen_random_uuid();
  insert into pitacco_private.customer_password_sessions
   (store_id,session_hash,phone,expires_at)
  values(sid,encode(sha256(convert_to(session_uuid::text,'UTF8')),'hex'),
    v_phone,now()+interval '90 days');
 else
  return jsonb_build_object('active',false,'error','Ação inválida');
 end if;

 select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb)
 into result_orders
 from (
  select
   o.id,public.pitacco_order_public_label(o.receipt,o.source) as number,
   o.created_at,o.status,o.gross as total,
   d.status as delivery_status,
   case when c.expires_at>now() then c.tracking_token else null end as tracking_token,
   case when d.logistics_provider='loja' and d.source='proprio'
             and d.status in ('atribuida','aceita','retirada')
    then pin.code else null end as delivery_code,
   coalesce((
    select jsonb_agg(jsonb_build_object('name',left(i->>'name',160),'quantity',i->'quantity'))
    from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array'
      then o.receipt->'items' else '[]'::jsonb end) i
   ),'[]'::jsonb) as summary
  from public.orders o
  join lateral (
   select c.tracking_token,c.expires_at
   from public.public_checkouts c
   where c.store_id=o.store_id and c.order_id=o.id
     and regexp_replace(coalesce(c.phone,c.payload->>'phone',''),'[^0-9]','','g')
       in (v_phone,'55'||v_phone)
   order by c.created_at desc limit 1
  ) c on true
  left join public.deliveries d on d.store_id=o.store_id and d.order_id=o.id
  left join public.pitacco_own_delivery_codes pin
    on pin.store_id=o.store_id and pin.delivery_id=d.id
  where o.store_id=sid and o.source='proprio'
    and o.created_at>=now()-interval '180 days'
  order by o.created_at desc limit 50
 ) q;
 return jsonb_build_object('active',true,'phone',v_phone,
  'session',session_uuid,'orders',result_orders);
end
$login$;
revoke all on function public.pitacco_customer_phone_access(text,text,text,text,uuid,text,uuid)
 from public,anon,authenticated;
grant execute on function public.pitacco_customer_phone_access(text,text,text,text,uuid,text,uuid)
 to anon,authenticated;

-- Recuperação no mesmo navegador só de pedidos VINCULADOS por token de checkout.
create or replace function public.pitacco_customer_device_active_pins(p_slug text,p_device text)
returns jsonb language plpgsql stable security definer set search_path=''
as $pins$
declare sid uuid; digest text;
begin
 if coalesce(p_device,'') !~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
  then return '[]'::jsonb;end if;
 select store_id into sid from public.public_menu_settings
 where slug=p_slug and enabled limit 1;
 if sid is null then return '[]'::jsonb;end if;
 digest:=encode(sha256(convert_to(p_device,'UTF8')),'hex');
 if not exists(select 1 from pitacco_private.customer_device_sessions ds
   where ds.store_id=sid and ds.device_hash=digest
   and ds.revoked_at is null and ds.expires_at>now())
  then return '[]'::jsonb;end if;
 return coalesce((
  select jsonb_agg(jsonb_build_object('order_id',l.order_id,'code',pin.code))
  from pitacco_private.customer_device_orders l
  join public.deliveries d on d.order_id=l.order_id and d.store_id=l.store_id
  join public.pitacco_own_delivery_codes pin
   on pin.store_id=d.store_id and pin.delivery_id=d.id
  where l.store_id=sid and l.device_hash=digest
   and d.source='proprio' and d.logistics_provider='loja'
   and d.status in ('atribuida','aceita','retirada')
 ),'[]'::jsonb);
end $pins$;
revoke all on function public.pitacco_customer_device_active_pins(text,text)
 from public,anon,authenticated;
grant execute on function public.pitacco_customer_device_active_pins(text,text)
 to anon,authenticated;

-- Códigos para gestores da loja, nunca retornados ao entregador.
-- Listagem limitada a entregas próprias ainda abertas.
create or replace function public.pitacco_merchant_active_delivery_codes(p_store uuid)
returns table(order_id uuid,code text)
language plpgsql stable security definer
set search_path to ''
as $$
begin
  if (select auth.uid()) is null or not public.is_store_manager(p_store) then
    raise exception 'Sem acesso a esta loja' using errcode='42501';
  end if;
  return query
  select o.id,pin.code
  from public.orders o
  join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
  join public.pitacco_own_delivery_codes pin
    on pin.delivery_id=d.id and pin.store_id=d.store_id
  where o.store_id=p_store and o.source='proprio'
    and d.source='proprio' and d.logistics_provider='loja'
    and d.status in ('atribuida','aceita','retirada')
    and o.status='accepted'
  order by o.created_at desc limit 100;
end
$$;
revoke all on function public.pitacco_merchant_active_delivery_codes(uuid)
  from public,anon,authenticated;
grant execute on function public.pitacco_merchant_active_delivery_codes(uuid)
  to authenticated;
