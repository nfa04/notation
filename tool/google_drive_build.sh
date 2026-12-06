#!/usr/bin/env bash
# Gives a build the Google Drive app registrations without them being in the repository (docs/google-drive-setup.md).
#
# Reads GOOGLE_DRIVE_DESKTOP_CLIENT_ID, GOOGLE_DRIVE_DESKTOP_CLIENT_SECRET, GOOGLE_DRIVE_ANDROID_CLIENT_ID and GOOGLE_DRIVE_IOS_CLIENT_ID
# from the environment (the release builds set them from the repository's secrets; any may be empty) and
#   * writes them to the JSON file named by the first argument, for `flutter build ... --dart-define-from-file=<file>`;
#   * sets the return scheme of the phones (com.googleusercontent.apps.<client id without .apps.googleusercontent.com>) in
#     android/gradle.properties and ios/Flutter/Release.xcconfig of this checkout. Run it on a build machine only: those two
#     changes are not for committing.
set -euo pipefail
out="${1:?usage: google_drive_build.sh <defines.json>}"

python3 - "$out" <<'PY'
import json, os, sys
keys = ['GOOGLE_DRIVE_DESKTOP_CLIENT_ID', 'GOOGLE_DRIVE_DESKTOP_CLIENT_SECRET', 'GOOGLE_DRIVE_ANDROID_CLIENT_ID', 'GOOGLE_DRIVE_IOS_CLIENT_ID']
with open(sys.argv[1], 'w') as f:
    json.dump({k: os.environ.get(k, '').strip() for k in keys}, f)
PY

scheme() { local id="${1%.apps.googleusercontent.com}"; echo "com.googleusercontent.apps.$id"; }
cd "$(dirname "$0")/.."
android="${GOOGLE_DRIVE_ANDROID_CLIENT_ID:-}"
ios="${GOOGLE_DRIVE_IOS_CLIENT_ID:-}"
if [ -n "${android// }" ]; then
  printf '\ngoogleDriveRedirectScheme=%s\n' "$(scheme "${android// }")" >> android/gradle.properties
fi
if [ -n "${ios// }" ]; then
  sed -i.bak "s/^GOOGLE_DRIVE_REDIRECT_SCHEME=.*/GOOGLE_DRIVE_REDIRECT_SCHEME=$(scheme "${ios// }")/" ios/Flutter/Release.xcconfig
  rm -f ios/Flutter/Release.xcconfig.bak
fi
echo "Google Drive: desktop $([ -n "${GOOGLE_DRIVE_DESKTOP_CLIENT_ID:-}" ] && echo set || echo none), android $([ -n "$android" ] && echo set || echo none), ios $([ -n "$ios" ] && echo set || echo none)"
