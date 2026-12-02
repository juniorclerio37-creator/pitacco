# Additional provider candidates (#247)
Candidate only; never used for live orders, payment or payouts. PagBank sandbox retains its existing Connect Vault and per-seller OAuth. Candidate query verifies app access only; does not verify client secret or seller identity. Mercado Pago payment-method GET tests access token only; not OAuth, webhook signature, environment or payment settlement. Production PagBank test is intentionally gated pending confirmation. 99Food stores opaque provider-issued credentials only; no guessed API endpoint, token schema or automatic activation. Individual seller onboarding remains a separate authorization flow; never use platform token for seller payments. WhatsApp postponed. 
Official references:
- https://developer.pagbank.com.br/reference/consultar-aplicacao
- https://developer.pagbank.com.br/docs/connect
- https://www.mercadopago.com.br/developers/pt/docs/your-integrations/credentials
- https://www.mercadopago.com.br/developers/pt/reference/online-payments/checkout-api-payments/payment-methods/get
- https://developer-food.99app.com/
Tests and deployment remain pending. Never store actual credentials in Git, test fixtures or logs.
