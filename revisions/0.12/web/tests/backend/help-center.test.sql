begin;
insert into auth.users(id,email) values
 ('71000000-0000-0000-0000-000000000011','help-manager@example.invalid'),
 ('71000000-0000-0000-0000-000000000012','help-other@example.invalid'),
 ('71000000-0000-0000-0000-000000000013','help-owner@example.invalid');
insert into pitacco_private.platform_owner(user_id) values('71000000-0000-0000-0000-000000000013');
insert into public.stores(id,name) values
 ('72000000-0000-0000-0000-000000000011','Loja Ajuda 1'),
 ('72000000-0000-0000-0000-000000000012','Loja Ajuda 2');
insert into public.store_members values
 ('72000000-0000-0000-0000-000000000011','71000000-0000-0000-0000-000000000011','gestor'),
 ('72000000-0000-0000-0000-000000000012','71000000-0000-0000-0000-000000000012','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','71000000-0000-0000-0000-000000000011',true);
do $test$
declare t uuid;
begin
 assert (public.pitacco_support_help_capabilities()->>'attachments')::boolean;
 t:=public.pitacco_support_create_with_image('72000000-0000-0000-0000-000000000011','pedidos','Pedido não localizado','O pedido não apareceu dentro do painel. Número do pedido: 12345','image/png','iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aC9kAAAAASUVORK5CYII=');
 perform set_config('test.help.ticket',t::text,true);
 assert public.pitacco_support_image(t)->>'mime'='image/png';
 assert public.pitacco_support_details(t)->'ticket'->>'description' like '%12345';
 assert public.pitacco_help_feedback('72000000-0000-0000-0000-000000000011','publish',true);
 assert public.pitacco_help_feedback('72000000-0000-0000-0000-000000000011','publish',false);
 begin
  perform public.pitacco_support_create_with_image('72000000-0000-0000-0000-000000000011','pedidos','Arquivo inválido','Tentativa de imagem inválida neste chamado.','image/png','YWJjZGVmZ2g=');
  raise exception 'Invalid signature accepted' using errcode='XX000';
 exception when raise_exception then null;end;
 assert jsonb_array_length(public.pitacco_support_list('72000000-0000-0000-0000-000000000011')->'rows')=1;
end $test$;
select set_config('request.jwt.claim.sub','71000000-0000-0000-0000-000000000012',true);
do $test$
begin
 begin
  perform public.pitacco_support_image(current_setting('test.help.ticket')::uuid);
  raise exception 'cross-store attachment exposure';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_help_feedback('72000000-0000-0000-0000-000000000011','publish',true);
  raise exception 'cross-store feedback write';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','71000000-0000-0000-0000-000000000013',true);
do $test$
begin
 assert public.pitacco_support_image(current_setting('test.help.ticket')::uuid)->>'mime'='image/png';
end $test$;
reset role;
do $test$
begin
 assert not has_table_privilege('authenticated','pitacco_private.support_ticket_images','SELECT');
 assert not has_table_privilege('authenticated','pitacco_private.help_feedback','INSERT');
 assert not has_function_privilege('anon','public.pitacco_support_image(uuid)','EXECUTE');
 assert (select count(*) from pitacco_private.help_feedback where article='publish' and store_id='72000000-0000-0000-0000-000000000011')=1;
end $test$;
rollback;
