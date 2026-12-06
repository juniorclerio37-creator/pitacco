#!/usr/bin/env bash
# Invoked by the private VPS timer. No secrets in arguments or output.
set -euo pipefail
set +x
if [[ "${PITACCO_MP_OAUTH_RENEWAL_TIMER_ENABLED:-false}" != true ]]; then
  printf '%s\n' 'Mercado Pago OAuth renewal: disabled'
  exit 0
fi
endpoint="${PITACCO_MP_OAUTH_RENEWAL_URL:-}"
key="${PITACCO_MP_OAUTH_RENEWAL_SCHEDULER_KEY:-}"
# Accept only the official API origin or the confirmed loopback gateway.
if [[ "$endpoint" != 'https://api.pitacco.com.br/functions/v1/integration-mercado-pago-oauth-renewal' && ! "$endpoint" =~ ^http://127\.0\.0\.1:[0-9]{1,5}/functions/v1/integration-mercado-pago-oauth-renewal$ ]]; then
  printf '%s\n' 'Mercado Pago OAuth renewal: invalid endpoint' >&2
  exit 1
fi
if [[ ! "$key" =~ ^[A-Za-z0-9_-]{43,128}$ ]]; then
  printf '%s\n' 'Mercado Pago OAuth renewal: invalid scheduler configuration' >&2
  exit 1
fi
# Do not pass the credential in argv, write it to disk, follow redirects or retry.
# The endpoint accepts a POST with no request body.
if ! status="$(printf 'url = "%s"\nheader = "x-pitacco-mp-renewal-key: %s"\n' "$endpoint" "$key" |
  curl -q --config - --noproxy '*' --request POST --connect-timeout 5 --max-time 50 --silent --output /dev/null --write-out '%{http_code}')"; then
  printf '%s\n' 'Mercado Pago OAuth renewal: transport unconfirmed' >&2
  exit 1
fi
unset key
case "$status" in
  200) printf '%s\n' 'Mercado Pago OAuth renewal: tick accepted' ;;
  409) printf '%s\n' 'Mercado Pago OAuth renewal: worker busy' ;;
  *) printf 'Mercado Pago OAuth renewal: HTTP %s\n' "$status" >&2; exit 1 ;;
esac
