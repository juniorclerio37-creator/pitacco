-- Apply to the active Pitacco database (VPS), before publishing the courier UI.
-- Manual delivery proof is not a customer PIN verification.
BEGIN;

CREATE TABLE IF NOT EXISTS pitacco_private.direct_delivery_confirmations (
 delivery_id uuid PRIMARY KEY REFERENCES public.deliveries(id) ON DELETE CASCADE,
 store_id uuid NOT NULL,
 order_id uuid NOT NULL,
 courier_id uuid NOT NULL,
 actor uuid NOT NULL,
 confirmed_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE pitacco_private.direct_delivery_confirmations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON pitacco_private.direct_delivery_confirmations FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION pitacco_private.is_direct_delivery_receipt(p_receipt jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $body$
 SELECT coalesce(p_receipt->>'sales_channel'='venda_direta'
 AND p_receipt->>'merchant_sale_mode'='entrega'
 AND p_receipt->'point_of_sale'='true'::jsonb,false)
$body$;
REVOKE ALL ON FUNCTION pitacco_private.is_direct_delivery_receipt(jsonb) FROM PUBLIC,anon,authenticated;

-- Retain original proof enforcement and iFood reconciliation. Refuse to
-- overwrite an unfamiliar implementation; rerunning this script is safe.
DO $patch$
DECLARE definition text;
 needle text := 'if new.arrived_at is null or new.delivery_code_verified_at is null then';
 replacement text := $branch$
  if new.source='proprio' and new.arrived_at is not null
   and exists(
    select 1 from pitacco_private.direct_delivery_confirmations proof
    join public.orders o on o.id=proof.order_id and o.store_id=proof.store_id
    where proof.delivery_id=new.id and proof.store_id=new.store_id
     and proof.order_id=new.order_id and proof.courier_id=new.courier_id
     and proof.actor=(select auth.uid()) and o.source='proprio'
     and pitacco_private.is_direct_delivery_receipt(o.receipt)
   ) then
   return new;
  end if;
  if new.arrived_at is null or new.delivery_code_verified_at is null then
$branch$;
BEGIN
 SELECT pg_get_functiondef('pitacco_private.require_courier_arrival_and_proof()'::regprocedure)
 INTO definition;
 IF position('pitacco_private.direct_delivery_confirmations' in definition)=0 THEN
  IF (length(definition)-length(replace(definition,needle,'')))/length(needle)<>1 THEN
   RAISE EXCEPTION 'Unexpected existing delivery proof guard; no changes applied';
  END IF;
  EXECUTE replace(definition,needle,replacement);
 END IF;
END $patch$;

-- Only assigned authenticated couriers see confirmation mode. Never return a PIN.
CREATE OR REPLACE FUNCTION public.pitacco_driver_own_code_lengths()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $body$
DECLARE result jsonb;
BEGIN
 IF (select auth.uid()) IS NULL OR NOT public.pitacco_courier_session_ready() THEN
  RAISE EXCEPTION 'Sessão do entregador não autorizada' USING errcode='42501';
 END IF;
 SELECT coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'delivery_id',d.id,
  'confirmation_mode',case when pitacco_private.is_direct_delivery_receipt(o.receipt) then 'manual' else 'code' end,
  'digits',case when pitacco_private.is_direct_delivery_receipt(o.receipt) then null else pg_catalog.length(pin.code) end
 ) order by d.created_at desc),'[]'::jsonb) INTO result
 FROM public.deliveries d
 JOIN public.couriers c ON c.id=d.courier_id AND c.active
  AND c.user_id=(select auth.uid())
  AND (c.store_id=d.store_id OR public.pitacco_courier_test_access(c.id,d.store_id))
 JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id AND o.source='proprio'
 LEFT JOIN public.pitacco_own_delivery_codes pin ON pin.delivery_id=d.id AND pin.store_id=d.store_id
 WHERE d.source='proprio' AND d.logistics_provider='loja'
 AND d.status IN ('atribuida','aceita','retirada')
 AND (pin.delivery_id IS NOT NULL OR pitacco_private.is_direct_delivery_receipt(o.receipt));
 RETURN result;
END $body$;
REVOKE ALL ON FUNCTION public.pitacco_driver_own_code_lengths() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.pitacco_driver_own_code_lengths() TO authenticated;

CREATE OR REPLACE FUNCTION public.pitacco_driver_confirm_direct_delivery(p_delivery uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $body$
DECLARE d public.deliveries%rowtype;
 o public.orders%rowtype;
 actor_id uuid := (select auth.uid());
 stamp timestamptz := pg_catalog.now();
BEGIN
 IF actor_id IS NULL OR NOT public.pitacco_courier_session_ready() THEN
  RAISE EXCEPTION 'Sessão não autorizada' USING errcode='42501';
 END IF;
 SELECT src.* INTO d FROM public.deliveries src
 JOIN public.couriers c ON c.id=src.courier_id AND c.active AND c.user_id=actor_id
 AND (c.store_id=src.store_id OR public.pitacco_courier_test_access(c.id,src.store_id))
 WHERE src.id=p_delivery AND src.source='proprio' AND src.logistics_provider='loja'
 FOR UPDATE OF src;
 IF NOT FOUND THEN RAISE EXCEPTION 'Entrega não autorizada' USING errcode='42501'; END IF;
 SELECT * INTO o FROM public.orders WHERE id=d.order_id AND store_id=d.store_id FOR UPDATE;
 IF NOT FOUND OR o.source IS DISTINCT FROM 'proprio'
 OR NOT pitacco_private.is_direct_delivery_receipt(o.receipt) THEN
  RAISE EXCEPTION 'Esta entrega exige o código original' USING errcode='42501';
 END IF;
 IF d.status='entregue' AND EXISTS(
  SELECT 1 FROM pitacco_private.direct_delivery_confirmations p
  WHERE p.delivery_id=d.id AND p.courier_id=d.courier_id AND p.actor=actor_id
 ) THEN
  RETURN pg_catalog.jsonb_build_object('delivered',true,'confirmation_mode','manual');
 END IF;
 IF d.status<>'retirada' OR d.arrived_at IS NULL THEN
  RAISE EXCEPTION 'Registre primeiro a chegada ao cliente' USING errcode='42501';
 END IF;
 IF pitacco_private.courier_payment_details(o.receipt,o.gross)->>'state'='collect' THEN
  RAISE EXCEPTION 'Confirme o recebimento da cobrança antes de finalizar' USING errcode='23514';
 END IF;
 INSERT INTO pitacco_private.direct_delivery_confirmations(delivery_id,store_id,order_id,courier_id,actor,confirmed_at)
 VALUES(d.id,d.store_id,d.order_id,d.courier_id,actor_id,stamp);
 UPDATE public.deliveries SET status='entregue',updated_at=stamp WHERE id=d.id;
 INSERT INTO public.operation_audit(store_id,order_id,actor,action,details)
 VALUES(d.store_id,d.order_id,actor_id,'courier_direct_delivery_confirmed',
 pg_catalog.jsonb_build_object('delivery',d.id,'courier',d.courier_id,'mode','merchant_direct_confirmation','confirmed_at',stamp));
 RETURN pg_catalog.jsonb_build_object('delivered',true,'confirmation_mode','manual');
END $body$;
REVOKE ALL ON FUNCTION public.pitacco_driver_confirm_direct_delivery(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_driver_confirm_direct_delivery(uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
