-- Run only on the active Pitacco VPS database as an administrator.
-- Read-only: does not expose cron command, queue secret, token, or credential.
begin read only;
select jobid,active,schedule,
 case when command like '%https://api.pitacco.com.br/functions/v1/ifood-orders/retry%' then 'pitacco-api'
 when command like '%mdevzehqcpcgxspwbiyz.supabase.co%' then 'legacy-cloud'
 else 'other-target-check-locally' end as target_class
from cron.job where jobname='pitacco-ifood-orders';
select j.jobid,r.start_time,r.end_time,r.status
from cron.job j join cron.job_run_details r using(jobid)
where j.jobname='pitacco-ifood-orders'
order by r.start_time desc limit 12;
select merchant_id,enabled,poll_after,last_poll_ok,
 poll_lease is not null and poll_after>now() as lease_active
from pitacco_private.ifood_merchants where test_only and credential is null;
select merchant_id,checked_at,http,events,acknowledged,ok
from pitacco_private.ifood_shipping_test_poll_log
order by checked_at desc limit 20;
rollback;
