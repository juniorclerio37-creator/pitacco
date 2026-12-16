# Compatibility review of operator-provided schema, 16 Dec 2026

The 11 divergent routines were inspected from the supplied SQL export. Do not commit the production export or any credentials. The changes here remain a candidate, not a production migration.

- iFood complete and 99Food legacy admission: preserve actual deployed body by renaming/wrapping it; do not replace with historical repository version. iFood suppression/cutoff and restricted phone storage must be retained. Reprint is preserved; the new print trigger supplies immutable brand.
- Scoped admission: preserve the installed verified own offline discounts, paid own with no collection, platform offline with no Pitacco collection, and recovered accepted receipt with fresh observation. Regression covers own offline and recovered online receipt and stale/invalid rejection. Host receipt generation is still old: port authoritative production projection and recovery before enabling any secondary connection.
- Action enqueue and own eligibility/assignment: keep only narrowly verified exceptions for earlier external-accept/ready reviews; never clear journal rows. Restore late isolated-stop allowance and manual transaction permit.
- The production PIN/eligibility calls food99_prod_payment_ready; partner completion/cancellation depends on food99_native_completion_eligible, and partner status calls food99_reconcile_native_accept. Their definitions were not in the 11-function export. Do not assume equivalent implementation. Need exact helper definitions and regression on full production-equivalent clone before replacing these functions.
- Reserve/can_send: production has different timing eligibility from older candidate. Preserve legacy behavior; adapt per-connection guards without removing current authorization, schedule, and state rules. Existing workers remain disabled pending this reconciliation.
- 78 triggers present; additional operational finance and suppression mechanisms must be retained. Test with exact hotfix overlays in clone. All historical uncertain/review records inspected belong to completed local orders; do not replay or delete.

No production DDL or service change; no actual authorization, financial transaction or provider POST.

## Native financial projection follow-up
The previous scoped platform receipt called native_financial_preview without scope; that helper then fell back to the pilot shop. Pass the same immutable scope all the way through, with real three-account synthetic integration tests covering native orderNew admission and cross-account rejection. Keep legacy defaults for existing callers. The full SQL dependency audit (production_dependencies_audit.sql) collects function definitions and table column metadata only; no customer/payment records. Review sensitive constants locally before sharing. It is not an executable migration. The actual host worker implementation also needs to be reconciled before cutover.
