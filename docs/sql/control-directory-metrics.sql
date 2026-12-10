-- Read-only directory metrics; apply on the VPS before expecting these fields.
create or replace function public.pitacco_control_directory_metrics(p_stores uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare result jsonb; start_at timestamptz:=(now() at time zone 'America/Sao_Paulo')::date::timestamp at time zone 'America/Sao_Paulo';
begin
 if auth.uid() is null or not public.pitacco_is_platform_owner() then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_stores is null or cardinality(p_stores)>20 then raise exception 'Seleção inválida' using errcode='22023';end if;
 select coalesce(jsonb_agg(jsonb_build_object('store_id',s.id,'orders_today',
 (select count(*) from public.orders o where o.store_id=s.id and o.created_at>=start_at and o.created_at<=now() and o.status<>'historical' and coalesce(o.receipt->>'is_test','false')<>'true' and coalesce(o.receipt->>'test','false')<>'true' and coalesce(o.receipt->>'ifood_test','false')<>'true'),
 'due_at',(select min(i.due_at) from pitacco_private.commercial_invoices i join pitacco_private.commercial_contracts c on c.id=i.contract_id
 join pitacco_private.commercial_closings b on b.contract_id=i.contract_id and b.kind=i.kind and b.period_end=i.period_end
 left join pitacco_private.commercial_manual_payments m on m.invoice_id=i.id
 where c.store_id=s.id and (c.valid_until_at is null or c.valid_until_at>now()) and m.invoice_id is null and b.state='calculated' and b.amount_cents=i.amount_cents))), '[]'::jsonb) into result
 from public.stores s where s.id=any(p_stores);
 return result;
end $f$;
revoke all on function public.pitacco_control_directory_metrics(uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_control_directory_metrics(uuid[]) to authenticated;
notify pgrst,'reload schema';
