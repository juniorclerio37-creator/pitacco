-- Only the backend may read the scope used for credential checks.
-- Return at most 21 IDs: the caller rejects oversized scopes rather than claiming partial success.
begin;
create function public.pitacco_ifood_candidate_scope(p_test boolean)
returns jsonb language sql stable security definer set search_path='' as $scope$
 select coalesce(jsonb_agg(m.merchant_id order by m.merchant_id),'[]'::jsonb)
 from (select merchant_id from pitacco_private.ifood_merchants
 where p_test is not null and enabled and credential is null and test_only=p_test
 order by merchant_id limit 21) m
$scope$;
revoke all on function public.pitacco_ifood_candidate_scope(boolean) from public,anon,authenticated;
grant execute on function public.pitacco_ifood_candidate_scope(boolean) to service_role;
notify pgrst,'reload schema';
commit;
