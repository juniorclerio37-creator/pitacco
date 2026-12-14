\set ON_ERROR_STOP on
BEGIN READ ONLY;
-- Source contracts only: no customer records, secrets, mutations or provider API calls.
SELECT 'COMPLETION_CONTRACT '||jsonb_build_object(
 'function',n.nspname||'.'||p.proname,
 'arguments',pg_get_function_identity_arguments(p.oid),
 'definition',pg_get_functiondef(p.oid)
)::text
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE p.prokind='f' AND n.nspname='pitacco_private' AND p.proname IN
 ('food99_production_complete_native','food99_prod_payment_ready',
  'food99_prod_own_commit_code','food99_prod_reconcile_external_completion',
  'food99_production_can_send','food99_native_financial_basis')
ORDER BY p.proname;
SELECT 'OPERATIONAL_CONSUMER '||jsonb_build_object(
 'function',n.nspname||'.'||p.proname,'arguments',pg_get_function_identity_arguments(p.oid),
 'native_basis',p.prosrc ilike '%food99_native_financial_basis%',
 'payment_ready',p.prosrc ilike '%food99_prod_payment_ready%',
 'payment_review',p.prosrc ilike '%provider_payment_review%'
)::text
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE p.prokind='f' AND n.nspname IN ('public','pitacco_private')
AND (p.prosrc ilike '%food99_native_financial_basis%' OR p.prosrc ilike '%food99_prod_payment_ready%')
ORDER BY n.nspname,p.proname;
ROLLBACK;
SELECT 'COMPLETION_CONTRACT_AUDIT_OK';
