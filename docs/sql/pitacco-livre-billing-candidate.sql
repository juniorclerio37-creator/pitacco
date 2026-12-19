-- STAGING ONLY: foundational billing change for Pitacco Livre.
-- Do not deploy independently of the signup, plan change and catalog release.
-- The internal 'complete' code is deliberately preserved for compatibility.
-- Existing contract snapshots, Flex contracts, issued invoices and Asaas IDs
-- are not modified. Run inside one explicit transaction.
begin;

create or replace function pitacco_private.livre_monthly_cents(p_amount numeric)
returns bigint language plpgsql immutable set search_path='' as $amount$
begin
 if p_amount is null or p_amount::text in ('NaN','Infinity','-Infinity')
    or p_amount<2990 or p_amount<>trunc(p_amount) then
   raise exception 'Informe um valor mensal de pelo menos R$ 29,90, em centavos inteiros' using errcode='22023';
 end if;
 -- The existing commercial invoice ledger uses bigint cents.
 return p_amount::bigint;
end $amount$;
revoke all on function pitacco_private.livre_monthly_cents(numeric) from public,anon,authenticated,service_role;

-- Keep the invoice as the immutable settlement authority. Both Pix and
-- reviewed manual payments already enter the commercial settlement ledger.
do $patch$
declare d text; a text;
begin
 select pg_get_functiondef('pitacco_private.ensure_fixo_prepaid_invoice(uuid)'::regprocedure) into d;
 if (length(d)-length(replace(d,'5990','')))/4<>2 then
  raise exception 'Emissão mensal divergente; requer revisão antes de publicar';
 end if;
 d:=replace(d,'5990','pitacco_private.livre_monthly_cents((c.terms->>''monthly_cents'')::numeric)');
 execute d;

 select pg_get_functiondef('pitacco_private.fixo_prepaid_manual_confirmed()'::regprocedure) into d;
 a:='if new.amount_cents<>5990 or i.amount_cents<>5990 then raise exception ''Valor inválido para o Completo Fixo'';end if;';
 if strpos(d,a)=0 then raise exception 'Confirmação mensal divergente';end if;
 d:=replace(d,a,$guard$if new.amount_cents is distinct from i.amount_cents or i.amount_cents is null or i.amount_cents<2990 then raise exception 'Pagamento não corresponde ao valor da fatura mensal';end if;$guard$);
 a:='values(c.store_id,''ativa'',59.90,';
 if strpos(d,a)=0 then raise exception 'Registro de mensalidade divergente';end if;
 d:=replace(d,a,'values(c.store_id,''ativa'',i.amount_cents::numeric/100,');
 execute d;
end $patch$;

notify pgrst,'reload schema';
commit;
