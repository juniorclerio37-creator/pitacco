#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ $# == 1 && ( "$1" == --check || "$1" == --once ) ]] || exit 2
[[ $(id -u) == 0 && -d /root/pitacco-migration ]] || exit 2
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -n 9 || { echo 99FOOD_CYCLE_BUSY; exit 0; }
export PITACCO_99FOOD_CYCLE_LOCK=held
exec node "$(dirname "$(realpath "$0")")/99food-sandbox-cycle.mjs" "$1"
