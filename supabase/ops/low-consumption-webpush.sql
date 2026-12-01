-- Run as the cron owner, after checking the existing queue claim predicate.
-- Only skip HTTP dispatch when no event is eligible; preserve schedule and retry policy.
-- Rollback: select cron.alter_job(jobid, command := 'select public.pitacco_dispatch_push_tick();')
--           from cron.job where jobname = 'pitacco-webpush-every-minute';
do $opt$
declare
  j record;
  guarded constant text := $cmd$select case when exists (
    select 1 from public.public_order_push_events e
    where e.processed_at is null and e.attempts < 6 and e.next_attempt_at <= now()
  ) then public.pitacco_dispatch_push_tick() else null::bigint end;$cmd$;
begin
  select jobid, command into strict j from cron.job
    where jobname = 'pitacco-webpush-every-minute';
  if j.command = guarded then return; end if;
  if trim(j.command) <> 'select public.pitacco_dispatch_push_tick();' then
    raise exception 'Unexpected webpush cron command; review before applying';
  end if;
  perform cron.alter_job(j.jobid, command := guarded);
end
$opt$;
