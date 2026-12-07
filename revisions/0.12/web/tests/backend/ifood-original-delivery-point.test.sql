begin;
insert into public.stores(id,name) values ('f9200000-0000-0000-0000-000000000001','Ponto iFood fixture');
insert into public.orders(id,store_id,channel,gross,status,preparation_status,source,receipt) values
 ('f9400000-0000-0000-0000-000000000001','f9200000-0000-0000-0000-000000000001','iFood',25,'accepted','ready','ifood','{"logistics":"loja","delivery_location":{"latitude":-22.7523,"longitude":-43.4567}}'),
 ('f9400000-0000-0000-0000-000000000002','f9200000-0000-0000-0000-000000000001','iFood',25,'accepted','ready','ifood','{"logistics":"loja","delivery_location":{"latitude":0,"longitude":0}}'),
 ('f9400000-0000-0000-0000-000000000003','f9200000-0000-0000-0000-000000000001','iFood',25,'accepted','ready','ifood','{"logistics":"marketplace","delivery_location":{"latitude":-22.7523,"longitude":-43.4567}}');
insert into public.deliveries(id,store_id,order_id,customer_name,address,source,logistics_provider,latitude,longitude) values
 ('f9500000-0000-0000-0000-000000000001','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000001','Fixture','Endereço original','ifood','loja',-22.70,-43.40),
 ('f9500000-0000-0000-0000-000000000002','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000002','Fixture','Endereço de reserva','ifood','loja',-22.70,-43.40),
 ('f9500000-0000-0000-0000-000000000003','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000003','Fixture','Parceiro','ifood','marketplace',-22.70,-43.40);
do $test$ begin
 assert (select latitude=-22.7523 and longitude=-43.4567 and address='Endereço original' from public.deliveries where id='f9500000-0000-0000-0000-000000000001');
 update public.deliveries set latitude=-22.80,longitude=-43.50 where id='f9500000-0000-0000-0000-000000000001';
 assert (select latitude=-22.7523 and longitude=-43.4567 from public.deliveries where id='f9500000-0000-0000-0000-000000000001');
 assert (select latitude=-22.70 and longitude=-43.40 from public.deliveries where id='f9500000-0000-0000-0000-000000000002');
 assert (select latitude=-22.70 and longitude=-43.40 from public.deliveries where id='f9500000-0000-0000-0000-000000000003');
 assert not has_function_privilege('authenticated','pitacco_private.ifood_original_delivery_point()','execute');
end $test$;
rollback;
