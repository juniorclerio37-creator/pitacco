-- Read-only operational check. No secrets or customer information.
select
 coalesce((select enabled from pitacco_private.mp_oauth_renewal_release where singleton),false) as renewal_release,
 coalesce((select enabled from pitacco_private.mp_commercial_pix_release where singleton),false) as checkout_release,
 (select count(*) from pitacco_private.mp_production_oauth_connection where expires_at>now() and expires_at<=now()+interval '7 days') as expiring_connections,
 (select count(*) from pitacco_private.mp_oauth_renewal_attempt where state='claimed' and created_at<now()-interval '5 minutes') as stale_claims,
 (select count(*) from pitacco_private.mp_oauth_renewal_attempt where state='review_required') as review_required,
 (select count(*) from pitacco_private.mp_oauth_renewal_attempt where state='completed') as completed;
