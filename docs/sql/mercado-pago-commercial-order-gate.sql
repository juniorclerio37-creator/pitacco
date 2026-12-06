-- Commercial Pix order gate. The existing checkout calculates the authoritative
-- cart, delivery fee and discounts before its INSERT. An unpaid intent cannot
-- reach orders, acceptance, kitchen, printing or commissions.
-- Not an activation migration; no payment method is published or enabled.
begin;
alter table pitacco_private.mp_commercial_pix_intent
 add column if not exists order_id uuid unique references public.orders(id) deferrable initially deferred;
create or replace function pitacco_private.mp_commercial_order_fingerprint(p_store uuid,p_request uuid,p_gross numeric,p_receipt jsonb,p_scheduled timestamptz)
returns text language sql immutable set search_path='' as $f$
 select pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(jsonb_build_object(
 'store',p_store,'request',p_request,'amount_cents',round(p_gross*100)::bigint,
 'receipt',p_receipt-array['payment_status','mp_payment_id','mp_intent_id'],
 'scheduled_epoch',extract(epoch from p_scheduled))::text,'UTF8')),'hex')
$f$;
revoke all on function pitacco_private.mp_commercial_order_fingerprint(uuid,uuid,numeric,jsonb,timestamptz) from public,anon,authenticated,service_role;

create or replace function pitacco_private.mp_commercial_order_gate()
returns trigger language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype; fingerprint text; cents integer;
begin
 if TG_OP='UPDATE' then
  if OLD.receipt->>'payment'='pix_mercado_pago' then
   if NEW.receipt->>'payment' is distinct from 'pix_mercado_pago' or NEW.id is distinct from OLD.id or NEW.store_id is distinct from OLD.store_id or NEW.request_id is distinct from OLD.request_id or NEW.gross is distinct from OLD.gross or NEW.receipt->>'mp_payment_id' is distinct from OLD.receipt->>'mp_payment_id' or NEW.receipt->>'mp_intent_id' is distinct from OLD.receipt->>'mp_intent_id' then
    raise exception 'Vínculo do pagamento Pix não pode ser alterado' using errcode='42501';
   end if;
  elsif NEW.receipt->>'payment'='pix_mercado_pago' then
   raise exception 'Pedido existente não pode ser convertido em Pix online' using errcode='42501';
  end if;
  return NEW;
 end if;
 if NEW.receipt->>'payment' is distinct from 'pix_mercado_pago' then return NEW;end if;
 if NEW.source is distinct from 'proprio' or NEW.request_id is null or NEW.id is null or NEW.status is distinct from 'pending' or NEW.gross is null or NEW.gross<=0 or NEW.gross>10000 or NEW.gross<>round(NEW.gross,2) then raise exception 'Checkout Pix inválido' using errcode='22023';end if;
 cents:=round(NEW.gross*100)::integer;
 fingerprint:=pitacco_private.mp_commercial_order_fingerprint(NEW.store_id,NEW.request_id,NEW.gross,NEW.receipt,NEW.scheduled_for);
 select * into a from pitacco_private.mp_commercial_pix_intent where store_id=NEW.store_id and checkout_id=NEW.request_id for update;
 if not found then
  -- The trusted checkout preparation function will catch this BEFORE any
  -- order is committed. Details expose only the calculated amount and hash.
  raise exception 'Pagamento Pix ainda não confirmado' using errcode='PMP01',detail=jsonb_build_object('amount_cents',cents,'checkout_fingerprint',fingerprint)::text;
 end if;
 if a.amount_cents<>cents or a.checkout_fingerprint<>fingerprint then raise exception 'Checkout Pix divergente' using errcode='22023';end if;
 if a.dispatch_state<>'recorded' or a.payment_status is distinct from 'approved' or a.payment_id is null or a.approved_at is null or a.order_id is not null then raise exception 'Pagamento Pix ainda não confirmado ou já utilizado' using errcode='42501';end if;
 update pitacco_private.mp_commercial_pix_intent set order_id=NEW.id where id=a.id;
 NEW.receipt:=NEW.receipt||jsonb_build_object('payment_status','paid','mp_payment_id',a.payment_id,'mp_intent_id',a.id,'amount_to_collect',0);
 return NEW;
end $f$;
revoke all on function pitacco_private.mp_commercial_order_gate() from public,anon,authenticated,service_role;
drop trigger if exists mp_commercial_order_gate on public.orders;
create trigger mp_commercial_order_gate before insert or update of receipt,gross,store_id,request_id,id on public.orders
 for each row execute function pitacco_private.mp_commercial_order_gate();
commit;
