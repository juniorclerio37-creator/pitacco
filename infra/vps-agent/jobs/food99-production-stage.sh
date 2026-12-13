#!/usr/bin/env bash
# Stage only: no listener, no service or database changes, no order mutations.
set +x
set -euo pipefail
umask 077
REF=b78f09b1c1649be605d0572ade2203e620a9903f
BASE=/root/pitacco-migration
STAGE="$BASE/99food-production-stage-b78f09b"
for c in gh git python3 flock systemd-creds; do command -v "$c" >/dev/null; done
[[ $(id -u) == 0 && -d "$BASE" && ! -L "$BASE" && ! -e "$STAGE" && ! -L "$STAGE" ]]
[[ $(stat -c '%u:%a' /etc/pitacco/99food-production) == 0:700 ]]
exec 9>"$BASE/99food-production-stage.lock"
flock -n 9
WORK=$(mktemp -d "$BASE/.food99-production-stage-XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
mkdir -m 0700 "$WORK/pacote"
while read -r hash path; do
 [[ "$path" == infra/99food-production/* ]]
 dest="$WORK/pacote/${path##*/}"
 gh api "repos/juniorclerio37-creator/pitacco/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
 [[ "$dest" != *.sh ]] || bash -n "$dest"
done <<'MANIFEST'
d9624d3b0e27e64cec0c599e61bf7dbcc85ec8a4 infra/99food-production/cache_current_token.py
601db93b445434b589932e8382aa635c89c2dfd4 infra/99food-production/enroll-credential.sh
2cee4313360e61b612c605b304d1ad765e2f92d3 infra/99food-production/inbox.py
cf356323bcb51fb6d9f7e2726d13483551d153fe infra/99food-production/plan_event.py
daafde1ffed66506b8ed1bbec1236cea326d28dc infra/99food-production/project_order.py
47fd8b9100d63abe6c04a5dce44727b496624c64 infra/99food-production/provider_reader.py
ca9513f39519ecb2a001f0a1844cb009a983df5a infra/99food-production/test_inbox.py
7accdb18ae817ccf4629d8c0c3c999c13cec4ef0 infra/99food-production/test_plan_event.py
67c7c4ddae2c975ea4a9280138458e9b1c61fbe4 infra/99food-production/test_project_order.py
4b0ddc2f88d76efcb0950c88081b94f5342e30c0 infra/99food-production/test_verify_event.py
5c21fad04711c39f53de8888112e1537791decdd infra/99food-production/verify-authorization.sh
590314a4128636c225b0db1a43f49a9b456ec096 infra/99food-production/verify_event.py
MANIFEST
cd "$WORK/pacote"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -v
# Cache the currently issued token. GET only; no refresh or change in provider.
PYTHONDONTWRITEBYTECODE=1 python3 cache_current_token.py
cd "$BASE"
mv "$WORK/pacote" "$STAGE"
echo FOOD99_PRODUCTION_PACKAGE_STAGED
echo WEBHOOK_DISABLED_NO_ORDER_CHANGE
