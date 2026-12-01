-- Preserve the 15-second courier notification schedule and both delivery/admin queues.
-- Include expired outbox cleanup because the existing claim RPC performs it.
-- The predicate is intentionally broader than the claim functions: false positives
-- are harmless and authorization stays inside the original worker.
do $opt$
declare
  j record;
  original constant text := $cmd$select net.http_post(
      url := 'https://mdevzehqcpcgxspwbiyz.supabase.co/functions/v1/courier-push',
      headers := jsonb_build_object('Content-Type','application/json','Authorization',
        'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name='pitacco_push_cron_secret')),
      body := '{}'::jsonb
    )
    where exists(select 1 from pitacco_private.courier_push_settings where enabled)
      and exists(select 1 from vault.secrets where name='pitacco_push_cron_secret');$cmd$;
  extra constant text := $guard$
      and (
        exists(select 1 from pitacco_private.courier_push_outbox
          where sent_at is null and expires_at>now() and available_at<=now() and attempts<3)
        or exists(select 1 from pitacco_private.courier_admin_push_jobs
          where status='pending' and sent_at is null and expires_at>now()
            and available_at<=now() and attempts<3)
        or exists(select 1 from pitacco_private.courier_push_outbox
          where expires_at<now()-interval '24 hours')
      );$guard$;
  guarded text := regexp_replace(original,';$','') || extra;
begin
  select jobid, command into strict j from cron.job
    where jobname = 'pitacco-courier-push';
  if btrim(j.command,E' \n\r\t') = guarded then return; end if;
  if btrim(j.command,E' \n\r\t') <> original then
    raise exception 'Unexpected courier push cron command; review before applying';
  end if;
  perform cron.alter_job(j.jobid,command := guarded);
end
$opt$;
-- Rollback: use cron.alter_job with the exact original command above.
