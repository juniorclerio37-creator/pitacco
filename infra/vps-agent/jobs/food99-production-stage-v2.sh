#!/usr/bin/env bash
# Stage and local self-test only. No live SQL, network receiver, refresh or provider POST.
set +x
set -euo pipefail
umask 077
REF=a1309e8d9b4c468330130c2a4bcab729cee247c8
BASE=/root/pitacco-migration
STAGE="$BASE/99food-production-stage-a1309e8"
for c in gh git python3 flock systemd-creds; do command -v "$c" >/dev/null; done
[[ $(id -u) == 0 && -d "$BASE" && ! -L "$BASE" && ! -e "$STAGE" && ! -L "$STAGE" ]]
[[ $(stat -c '%u:%a' /etc/pitacco/99food-production) == 0:700 ]]
exec 9>"$BASE/99food-production-stage.lock"
flock -n 9
WORK=$(mktemp -d "$BASE/.food99-production-stage-XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
mkdir -m 0700 "$WORK/pacote"
while read -r hash path; do
 case "$path" in infra/99food-production/*|docs/sql/99food-production-*.sql) ;; *) exit 1;; esac
 dest="$WORK/pacote/${path##*/}"
 gh api "repos/juniorclerio37-creator/pitacco/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
 [[ "$dest" != *.sh ]] || bash -n "$dest"
done <<'MANIFEST'
8bc5d92191432402bd6e94207b83d13d43a2ce55 infra/99food-production/action_worker.py
4f25ef730d1db88e09d0398e73d4491200709f09 infra/99food-production/admission_worker.py
d9624d3b0e27e64cec0c599e61bf7dbcc85ec8a4 infra/99food-production/cache_current_token.py
570949d24be707000efa5bb0f5668618315925ae infra/99food-production/database_adapter.py
601db93b445434b589932e8382aa635c89c2dfd4 infra/99food-production/enroll-credential.sh
5f2a9bdffb64b772f0919a8881abf04fae85beac infra/99food-production/event_codec.py
71b2353c141a7e714e272a6169e1df0d02a29fcc infra/99food-production/inbox.py
4c0b27a48c61fb4bad5a454853a4902b89ad6b41 infra/99food-production/intake_worker.py
06fdb3fa6e2f16f33c227d582455864330f369a5 infra/99food-production/order_actions.py
4788f99b4b14ad774c28a0fc04454ef77e7ad055 infra/99food-production/partner_logistics.py
a7d5454e788e5886f2b2034328f65741278de2e7 infra/99food-production/pitacco_receipt.py
e4cb0f4c6d44af2b1da1a50134cbb6fd26e50117 infra/99food-production/plan_event.py
a2a1ce445760727c80f8a7367d72922401a2f70b infra/99food-production/project_order.py
47fd8b9100d63abe6c04a5dce44727b496624c64 infra/99food-production/provider_reader.py
eecbfdca879d9a9c85ca2740a16648bbf8737757 infra/99food-production/provider_writer.py
0efd81e1b8f9c44dacfe0eca4f30a801271dd2bc infra/99food-production/receiver.py
96ace8bf24d3ca3a6a35ccaf5accca044b7e3fef infra/99food-production/test_action_worker.py
5b36ec6a51275e0aa0182b0edef3dcd11fa093f0 infra/99food-production/test_admission_worker.py
bbad7b16e54741adeff341ad0a4d70d7bf223129 infra/99food-production/test_event_codec.py
ca9513f39519ecb2a001f0a1844cb009a983df5a infra/99food-production/test_inbox.py
9162a877f84f8a0c4ddf4c82e006c9e391cb4b4f infra/99food-production/test_intake_worker.py
d9ed75002348ec7be7b4cc17dcd223668662164d infra/99food-production/test_order_actions.py
b2b5419c65820a769f9110fc4a27d56c88e1536f infra/99food-production/test_partner_logistics.py
5be61d63937aa0307653c796dcb1d5a8c6eb7e84 infra/99food-production/test_pitacco_receipt.py
7accdb18ae817ccf4629d8c0c3c999c13cec4ef0 infra/99food-production/test_plan_event.py
4ff50801c770b15f9c6d81747e3de7dec5d70093 infra/99food-production/test_project_order.py
73e63e4c5746c362c399f9a7696f34a88f66e2b7 infra/99food-production/test_provider_writer.py
131e8ae9ac254db21f92be2b57399f4dbee46426 infra/99food-production/test_receiver.py
4b0ddc2f88d76efcb0950c88081b94f5342e30c0 infra/99food-production/test_verify_event.py
4210265128542c8532c63e3426caf98b890ceb4c infra/99food-production/token_reader.py
5c21fad04711c39f53de8888112e1537791decdd infra/99food-production/verify-authorization.sh
991ceaa256c920ad90e51c19711f92f004423f2d infra/99food-production/verify_event.py
4595de36f6a802af8b4b6aa46decf2f62024f3e8 docs/sql/99food-production-actions.sql
6f15ab222ef8edf83787383008d80cf85adce2d9 docs/sql/99food-production-admission.sql
MANIFEST
cd "$WORK/pacote"
# Use the existing system cryptography package; do not upgrade the VPS or install
# arbitrary dependencies during this isolated staging operation.
python3 -c 'from cryptography.hazmat.primitives.ciphers.aead import AESGCM'
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -v
PYTHONDONTWRITEBYTECODE=1 python3 -c 'from token_reader import read_token; read_token(); print("TOKEN_CACHE_VALIDADO_SEM_REFRESH")'
cd "$BASE"
mv "$WORK/pacote" "$STAGE"
echo FOOD99_PRODUCTION_PACKAGE_STAGED
echo WEBHOOK_DISABLED_NO_ORDER_CHANGE
