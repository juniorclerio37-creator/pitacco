# Integration Hub — evolution of the existing Control Center menu

Phase 1: responsive catalog, provider categories, search, existing homologation tools, and real iFood commercial linking status. No new connection is enabled by catalog entries. Preserve active iFood Order/Events, existing merchant links, tokens, jobs, and webhooks. 99Food and 99Entrega are independent connectors: official 99Entrega docs https://entrega-api.99app.com/doc/ describe OAuth client credentials and sandbox; official 99Food portal https://developer-food.99app.com/ handles marketplace. iFood Shipping remains independently gated.

## Acceptance roadmap (issue #247)
- Inventory existing runtime credential resolution and management UI, including Firebase, PagBank, iFood, Asaas and SendPulse. Do not replace a working credential or move it into client-side storage. No blind production migration.
- Implement owner-only, MFA-revalidated server-side secret vault management with write-only fields, redacted status, separate environment and store scopes, versioned rotation and audit. Existing connections continue unchanged until individually verified migration.
- Provider manifests: exact official endpoints, allowed operations, separate sandbox and production, provider-specific signatures and authentication. Deny arbitrary destinations, redirects, internal networks, custom code and unapproved HTTP methods. No generic secret-bearing proxy.
- Configuration wizard: requirements, credentials, non-mutating auth check, webhook registration/verification, sandbox tests and evidence, explicit provider approval, explicit production authorization and pause. Never silently switch to production.
- Webhook ingress: validate provider signature and replay bounds before processing; durable idempotency, tenant binding, redacted diagnostics, bounded retry and manual replay only with business-level dedupe.
- Logistics: normalize quote, request, track and cancel; bind to order/store; require confirmation of actual cost, prevent duplicate dispatch across providers, and do not use real customer data in sandbox. 99Entrega, iFood Shipping, Uber Direct and Lalamove require separate official connector validation.
- Payments: no live charges/refunds as generic tests; use official sandbox and reconcile authenticated events with amount, currency, account and order.
- Merchant authorization: official OAuth or documented provider flow, store-level permissions and explicit consent. Never expose platform credentials to merchant.
- Release: test unauthorized access, cross-tenant isolation, secret/log leaks, replay, rotation and rollback, mobile/tablet/desktop and dark theme. Production publication only after review. Existing portal approvals remain external.

This phase is catalog/navigation, not a completed vault or new provider implementation. Existing actions remain available; no production integration has been changed.
