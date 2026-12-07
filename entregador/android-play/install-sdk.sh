#!/usr/bin/env bash
set -euo pipefail
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
test -n "$sdk"
if [[ ! -s "$sdk/platforms/android-36/android.jar" || ! -x "$sdk/build-tools/35.0.0/aapt" ]]; then
  manager="$sdk/cmdline-tools/latest/bin/sdkmanager"
  if [[ ! -x "$manager" ]]; then
    manager=$(find "$sdk/cmdline-tools" -type f -name sdkmanager -print -quit)
  fi
  test -x "$manager"
  "$manager" --sdk_root="$sdk" 'platforms;android-36' 'build-tools;35.0.0'
fi
test -s "$sdk/platforms/android-36/android.jar"
test -x "$sdk/build-tools/35.0.0/aapt"
