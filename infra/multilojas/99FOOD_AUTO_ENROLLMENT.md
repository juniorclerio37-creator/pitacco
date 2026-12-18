# 99Food: automatic preparation after official binding

The owner approves and generates an official invitation. The merchant grants permission.
If 99Food still requires a developer-portal binding, the owner copies the exact
connection UUID as AppShopID from Control Center. No undocumented endpoint or
browser session is used. The worker then checks the official token and shop detail
with that AppShopID, verifies the exact Shop ID, and prepares the isolated
encrypted credential via the existing coordinator. The separate existing activation
timer independently re-verifies and enables the operational gates.

The first pending approved account is selected per minute; failed attempts are
retried at most once every 10 minutes per review. Expired or rejected reviews,
changed approvers, outstanding invitation generation and the legacy shop are
excluded. The final SQL write locks and rechecks the current review and claim.
No credential or provider error details appear in logs. No secret is copied into
SQL, and existing credential files are never overwritten. A different official
shop name is never trusted until both identifiers are confirmed; if the API does
not return a name, the editable initial brand is 99Food plus its Shop ID.

Deploy only after the SQL rehearsal and CI pass: install the new SQL with
ON_ERROR_STOP, copy the worker and both unit files, run the Python tests against
the installed host dependencies, then enable the new timer. Do not replace the
existing provider, credential or activation code. No Edge restart is required.
To stop new enrollment attempts, disable and stop only
pitacco-99food-auto-enrollment.timer; already linked accounts keep their current
operational state.

## Lock coordination
The automatic worker holds its own `.auto-enrollment.lock`. A read-only eligibility hint skips the shared credential lock while the queue is empty. Pending work retries the existing exclusive lock for up to two seconds without claiming until the lock and 30-second gate are available. The lock is released after the official token request (or before shop verification on recovery); the existing coordinator and SQL claim remain authoritative. This does not modify legacy workers or SQL. Real authentication still briefly holds the shared lock, and a persistently busy lock defers the attempt to the next timer tick.
