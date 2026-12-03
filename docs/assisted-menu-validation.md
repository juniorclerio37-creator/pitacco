# Assisted menu #248 — validation gates

Run from a fresh checkout of the work branch. Never set DATABASE_URL to the real Pitacco database. Use a disposable PostgreSQL 17 service with no published ports, or the isolated PGlite harness where supported. The existing backend runner creates fixtures, including auth and storage metadata, and rolls back assisted-menu test data. It does not exercise real Storage HTTP uploads.

Required before deployment:
- node --test tests/assisted-menu-contract.test.mjs
- restore sources; run web/tests/backend/run.mjs against a fresh disposable PostgreSQL 17 database.
- compile both web builds using the existing scripts, never publish during validation.
- browser smoke test on isolated accounts: merchant photo-only upload, PDF upload, 2FA administrative access, cross-tenant denial, editing, review, approval, cancellation, correction, notifications.
- Test real Storage bytes and MIME verification (the browser check is not a server-side malware scan). Treat original attachments as untrusted downloads; do not execute or render arbitrary PDF/HTML inline. Test image re-encoding and malformed uploads. A server-side scanning/quarantine policy and retention limits need explicit validation before enabling uploads publicly.
- Product photo publication currently performs a public-bucket copy after the merchant confirms and before the SQL import. If SQL fails, public objects may remain unreferenced; never automatically delete an object based only on its age. Reconcile with product references and pending approval requests, then remove via Storage API only after confirming no references. Do not remove directly from storage.objects.
- The publish SQL is additive, not replace mode; same-name/category duplicates are skipped. Product photo URLs target the approved VPS domain. Do not apply the migration to the original cloud production instance without environment review.
- No Firebase dependency for in-panel alerts; external notifications are not part of this change.
- No application or database cutover until security tests, fresh data sync, credentials management, webhook and automation transition are validated.
