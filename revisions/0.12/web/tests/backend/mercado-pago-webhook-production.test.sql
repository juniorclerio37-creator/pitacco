begin;
insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext) values
 ('mercado-pago','sandbox',1,'fixture','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA'),
 ('mercado-pago','production',1,'fixture','BBBBBBBBBBBBBBBB','BBBBBBBBBBBBBBBBBBBBBBBB');
set local role service_role;
do $t$ begin
 assert public.pitacco_mp_webhook_production_envelope()->>'iv'='BBBBBBBBBBBBBBBB';
 assert public.pitacco_mp_webhook_production_record(1,'123','req-1','1742505638683')->>'duplicate'='false';
 assert public.pitacco_mp_webhook_production_record(1,'123','req-1','1742505638683')->>'duplicate'='true';
 begin perform public.pitacco_mp_webhook_production_record(1,'456','req-1','1742505638683');raise exception 'conflicting receipt accepted';exception when unique_violation then null;end;
end $t$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where provider='mercado-pago' and environment='production';
set local role service_role;
do $t$ begin
 assert public.pitacco_mp_webhook_production_envelope() is null;
 begin perform public.pitacco_mp_webhook_production_record(1,'123','req-2','1742505638683');raise exception 'revoked credential accepted';exception when insufficient_privilege then null;end;
end $t$;
reset role;
do $t$ begin
 assert (select count(*) from pitacco_private.mercado_pago_production_webhook_inbox)=1;
 assert not has_table_privilege('authenticated','pitacco_private.mercado_pago_production_webhook_inbox','select');
 assert not has_function_privilege('authenticated','public.pitacco_mp_webhook_production_envelope()','execute');
 assert not has_function_privilege('authenticated','public.pitacco_mp_webhook_production_record(bigint,text,text,text)','execute');
end $t$;
rollback;
