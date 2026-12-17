-- The previous primary guard must still reject unknown money without its
-- original ledger. Secondary and verified primary orders are not conflated.
do $coexist$
declare o uuid; r jsonb; a uuid; old_gross numeric;
begin
 select p.id,p.receipt,p.store_id,p.gross into o,r,a,old_gross
 from public.orders p join pitacco_private.marketplace_99food_operational_finance_v2 f on f.order_id=p.id
 where f.state='verified' limit 1;
 assert o is not null;
 begin
  update public.orders set gross=null where id=o;
  raise exception 'Scoped verified money was erased';
 exception when check_violation then null;end;
 begin
  insert into public.orders(store_id,channel,source,status,preparation_status,gross,fees,request_id,receipt)
  values(a,'99Food','99food','pending','preparing',null,null,gen_random_uuid(),
    (r-array['marketplace_connection_id','marketplace_identity','provider_operational_payment_verified'])||
     '{"external_order_id":"9000000000000000988","provider_finance_state":"unreconciled"}'::jsonb);
  raise exception 'Unbound unknown money accepted';
 exception when check_violation then null;end;
 assert (select gross=old_gross from public.orders where id=o);
end $coexist$;
