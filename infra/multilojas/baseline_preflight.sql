-- Preflight only; run inside a READ ONLY transaction. No DDL, no activation.
-- These expected hashes are the EXACT validated CI baseline, not production.
-- Any mismatch blocks promotion until reviewed and a new clone test passes.
with expected(signature,digest) as (values
 ('pitacco_private.food99_production_reserve(p_id uuid)','8c89c29e4bf8984beda012d7bdc1cd6f'),
 ('pitacco_private.food99_native_financial_basis(p_receipt jsonb)','3799af87300aa8f7e6dbc82c384380ab'),
 ('pitacco_private.courier_queue_channel_eligible(p_delivery uuid)','d54f426923b33996bac2583512b588ec'),
 ('public.reprint_order(p_order uuid, p_request uuid, p_reason text)','3e0b30f8fa183d60ac974969f79e3dfc'),
 ('public.pitacco_ifood_central_request(p_store uuid, p_merchant uuid)','36cac037728f3ee946f52c01331a39da'),
 ('pitacco_private.food99_production_can_send(p_id uuid, p_reserved boolean)','89ac9c1458801f9a5846e6cf05138beb'),
 ('public.pitacco_ifood_complete(p_event uuid, p_lease uuid, p_order jsonb, p_test boolean)','f621e9b6e00164c929aba9e9848e187b'),
 ('public.pitacco_ifood_central_approve(p_request uuid, p_actor uuid, p_merchant uuid, p_provider_name text)','ed8dd2e556de86487c940968a414c78a'),
 ('pitacco_private.food99_prod_own_eligible(p_delivery uuid, p_actor uuid, p_action text, p_expected integer)','6fd783a6ec9c31f14802d0fba4f0b592'),
 ('pitacco_private.food99_production_enqueue(p_order uuid, p_actor uuid, p_action text, p_reason_id integer, p_reason text)','4d055ab3a1538ff1d93ab27e283cb99e'),
 ('pitacco_private.food99_production_reconcile_cancel(p_external text, p_request uuid, p_status integer, p_observed bigint)','04cc9d7655cb95141e15ffdb6ef4cb9d'),
 ('pitacco_private.food99_prod_own_commit_code(p_id uuid, p_delivery uuid, p_actor uuid, p_status integer, p_observed bigint)','49c2950f13c168ba6516a81201d6be89'),
 ('pitacco_private.food99_production_admit(p_store uuid, p_request uuid, p_event_digest text, p_event_time bigint, p_receipt jsonb)','6c994abd7f4def4d56fc67b20e46ab76'),
 ('public.pitacco_own_return_confirm_compact(p_delivery uuid, p_inspection jsonb, p_received_name text, p_discount boolean, p_authorized boolean)','d0af75e6527c86fd63f51e3b9a3a48d4'),
 ('pitacco_private.food99_production_record_partner(p_external text, p_request uuid, p_event bigint, p_delivery integer, p_status integer, p_observed bigint)','ae5930a54d1ca980402ba7cef9482a3a'),
 ('pitacco_private.food99_prod_guard_assignment(p_delivery uuid, p_order uuid, p_store uuid, p_courier uuid, p_lat double precision, p_lng double precision, p_due timestamp with time zone)','3526a9c57f41138274a23848a4d1dc94')
), actual as (
 select n.nspname||'.'||p.proname||'('||pg_get_function_identity_arguments(p.oid)||')' signature,
 md5(pg_get_functiondef(p.oid)) digest
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where p.prokind='f' and n.nspname in ('public','pitacco_private')
)
select jsonb_build_object('ready',count(*) filter(where a.digest is distinct from e.digest)=0,
 'matches',count(*) filter(where a.digest=e.digest),'differences',count(*) filter(where a.digest is distinct from e.digest),
 'requires_review',coalesce(jsonb_agg(e.signature order by e.signature) filter(where a.digest is distinct from e.digest),'[]'::jsonb))
from expected e left join actual a using(signature);
