#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Sign the Android app's release build with the GeckoHarbor app signing key (make android-sign).
#
#   tools/sign_apk.sh UNSIGNED.apk OUT.apk
#
# apksigner asks for the key's password in this terminal; it isn't stored anywhere. The key is
# ~/.local/share/geckoharbor/android-signing/geckoharbor-app.p12 (GH_APP_KEYSTORE), alias geckoharbor; it never
# goes into a repository. Keep a backup of it: without it, the app can't be updated (only reinstalled).
set -eu
unsigned=$1 out=$2
ks=${GH_APP_KEYSTORE:-$HOME/.local/share/geckoharbor/android-signing/geckoharbor-app.p12}
[ -r "$ks" ] || { echo "No app signing key at $ks"; exit 1; }
[ -r "$unsigned" ] || { echo "No unsigned APK at $unsigned (make android-apk first)"; exit 1; }
sdk=$(sed -n 's/^sdk.dir=//p' "$(dirname "$0")/../android/local.properties" 2>/dev/null)
sdk=${ANDROID_HOME:-$sdk}
bt=$(ls -d "$sdk"/build-tools/* 2>/dev/null | sort -V | tail -1)
[ -x "$bt/apksigner" ] || { echo "No apksigner in the Android SDK ($sdk/build-tools)"; exit 1; }
mkdir -p "$(dirname "$out")"
"$bt/zipalign" -f -p 4 "$unsigned" "$out.aligned"
"$bt/apksigner" sign --ks "$ks" --ks-key-alias geckoharbor --out "$out" "$out.aligned"
"$bt/apksigner" verify --print-certs "$out" | grep -E "Signer #1 certificate (DN|SHA-256)"
echo "Signed: $out"
