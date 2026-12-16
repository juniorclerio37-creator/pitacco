begin read only;
set local statement_timeout='15s';
select jsonb_build_object('ifood', (select jsonb_build_object('total',count(*),'enabled',count(*) filter(where enabled and not test_only)) from pitacco_private.ifood_merchants),
 'actions',(select coalesce(jsonb_object_agg(state,n),'{}'::jsonb) from (select state,count(*) n from pitacco_private.food99_production_actions group by state) a),
 'own',(select coalesce(jsonb_object_agg(state,n),'{}'::jsonb) from (select state,count(*) n from pitacco_private.food99_production_own_journal group by state) a)) as pending;
rollback;
