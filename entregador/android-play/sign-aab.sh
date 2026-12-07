#!/usr/bin/env bash
# Use only a dedicated upload key. Never export or transfer the signing key here.
set -euo pipefail
umask 077
input=${1:?AAB unsigned required}
output=${2:?output directory required}
: "${PITACCO_PLAY_UPLOAD_KEYSTORE:?}"
: "${PITACCO_PLAY_UPLOAD_KEYSTORE_PASSWORD:?}"
: "${PITACCO_PLAY_UPLOAD_KEY_PASSWORD:?}"
: "${PITACCO_PLAY_UPLOAD_KEY_ALIAS:?}"
: "${PITACCO_PLAY_UPLOAD_CERT_SHA256:?}"
expected=$(printf '%s' "$PITACCO_PLAY_UPLOAD_CERT_SHA256" | tr -d ':[:space:]' | tr '[:upper:]' '[:lower:]')
[[ $expected =~ ^[0-9a-f]{64}$ ]]
actual=$(keytool -exportcert -keystore "$PITACCO_PLAY_UPLOAD_KEYSTORE" -alias "$PITACCO_PLAY_UPLOAD_KEY_ALIAS" -storepass:env PITACCO_PLAY_UPLOAD_KEYSTORE_PASSWORD | sha256sum | cut -d' ' -f1)
[[ "$actual" == "$expected" ]] || { echo 'Upload certificate mismatch' >&2; exit 1; }
test -s "$input"
if unzip -Z1 "$input" | grep -Ei '^META-INF/[^/]+\.(SF|RSA|DSA|EC)$'; then echo 'Expected unsigned AAB' >&2; exit 1; fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
signed="$tmp/Pitacco-Entregador-Play-2.0.22.aab"
jarsigner -keystore "$PITACCO_PLAY_UPLOAD_KEYSTORE" -storepass:env PITACCO_PLAY_UPLOAD_KEYSTORE_PASSWORD -keypass:env PITACCO_PLAY_UPLOAD_KEY_PASSWORD -signedjar "$signed" "$input" "$PITACCO_PLAY_UPLOAD_KEY_ALIAS"
LC_ALL=C jarsigner -verify "$signed" | grep -F 'jar verified.'
cert=$(LC_ALL=C keytool -printcert -jarfile "$signed" | awk '/SHA256:/{print $2}' | tr -d ':' | tr '[:upper:]' '[:lower:]')
[[ "$cert" == "$expected" ]]
mkdir -p "$output"
cp "$signed" "$output/"
keytool -exportcert -rfc -keystore "$PITACCO_PLAY_UPLOAD_KEYSTORE" -alias "$PITACCO_PLAY_UPLOAD_KEY_ALIAS" -storepass:env PITACCO_PLAY_UPLOAD_KEYSTORE_PASSWORD > "$output/upload-certificate.pem"
(cd "$output" && sha256sum Pitacco-Entregador-Play-2.0.22.aab > SHA256-AAB.txt)
