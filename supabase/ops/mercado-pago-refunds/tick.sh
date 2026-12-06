#!/usr/bin/env bash
# Invoked by the private VPS timer. No secrets in arguments or output.
set -euo pipefail
set +x
if [[ "${PITACCO_MP_COMMERCIAL_REFUND_TIMER_ENABLED:-false}" != true ]]; then
  printf '%s\n' 'Mercado Pago refund: disabled'
  exit 0
fi
endpoint="${PITACCO_MP_COMMERCIAL_REFUND_URL:-}"
key="${PITACCO_MP_COMMERCIAL_REFUND_SCHEDULER_KEY:-}"
# Accept only the official API origin or the confirmed loopback gateway.
if [[ "$endpoint" != 'https://api.pitacco.com.br/functions/v1/integration-mercado-pago-commercial-refund' && ! "$endpoint" =~ ^http://127\.0\.0\.1:[0-9]{1,5}/functions/v1/integration-mercado-pago-commercial-refund$ ]]; then
  printf '%s\n' 'Mercado Pago refund: invalid endpoint' >&2
  exit 1
fi
if [[ ! "$key" =~ ^[A-Za-z0-9_-]{43,128}$ ]]; then
  printf '%s\n' 'Mercado Pago refund: invalid scheduler configuration' >&2
  exit 1
fi
# Do not pass the credential in argv, write it to disk, follow redirects or retry.
# The endpoint accepts a POST with no request body.
if ! status="$(printf 'url = "%s"\nheader = "x-pitacco-mp-refund-key: %s"\n' "$endpoint" "$key" |
  curl -q --config - --noproxy '*' --request POST --connect-timeout 5 --max-time 95 --silent --output /dev/null --write-out '%{http_code}')"; then
  printf '%s\n' 'Mercado Pago refund: transport unconfirmed' >&2
  exit 1
fi
unset key
case "$status" in
  200) printf '%s\n' 'Mercado Pago refund: tick accepted' ;;
  *) printf 'Mercado Pago refund: HTTP %s\n' "$status" >&2; exit 1 ;;
esac
