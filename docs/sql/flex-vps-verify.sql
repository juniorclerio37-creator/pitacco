-- Run AFTER the correction SQL in the same rollback rehearsal or installation
-- transaction. No calls to billing, external providers, or order mutations.
do $verify$
declare r jsonb; s uuid; wed date;
begin
 if to_regprocedure('pitacco_private.commission_product_base_by_source(text,jsonb)') is null
 or to_regclass('pitacco_private.flex_commission_legacy_periods') is null
 then raise exception 'Correção não instalada';end if;
 if pitacco_private.commission_product_base_by_source('ifood','{"subtotal":100,"discount":20,"delivery_fee_original":10,"delivery_fee_discount":10}') is distinct from 9000::bigint
 or pitacco_private.commission_product_base_by_source('proprio','{"subtotal":100,"discount":20}') is distinct from 8000::bigint
 then raise exception 'Base de comissão divergente';end if;
 if exists(select 1 from pitacco_private.commercial_invoices i where i.kind='commission' and not exists(
 select 1 from pitacco_private.flex_commission_legacy_periods l where l.contract_id=i.contract_id and l.period_end=i.period_end))
 then raise exception 'Período de fatura anterior não preservado';end if;
 if has_function_privilege('authenticated','pitacco_private.commission_product_base_by_source(text,jsonb)','execute')
 or has_function_privilege('anon','pitacco_private.commission_product_base_by_source(text,jsonb)','execute')
 then raise exception 'Permissão indevida';end if;
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 for s in select distinct c.store_id from pitacco_private.commercial_contracts c
 where c.plan_code='free' and c.effective_from<=(now() at time zone 'America/Sao_Paulo')::date
 and (c.valid_from_at is null or c.valid_from_at<=now()) and (c.valid_until_at is null or c.valid_until_at>now()) loop
  r:=pitacco_private.commercial_amount_calculate(s,null);
  if (r->>'period_start')::date is distinct from wed
  or (r->>'period_end_exclusive')::date is distinct from wed+7
  or (r->>'due_at')::timestamptz is distinct from ((wed+7+time '23:59') at time zone 'America/Sao_Paulo')
  or (r->>'grace_until')::timestamptz is distinct from ((wed+9+time '23:59') at time zone 'America/Sao_Paulo')
  then raise exception 'Ciclo comercial divergente';end if;
 end loop;
end $verify$;
select 'PASS: base, ciclo, privilégios e períodos anteriores' as result;
