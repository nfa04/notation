#!/usr/bin/env bash
# Two versions of the app sync with each other (test/cross_version/two_versions_sync_test.dart says how).
#   tool/cross_version/run.sh <pair name> <checkout of side a> <checkout of side b> <folder for the logs>
# Both checkouts must have had `flutter pub get` and `flutter build linux --debug`. The exit code is 0 when neither side found a problem.
set -u
pair=$1 a=$(realpath "$2") b=$(realpath "$3") out=$4
here=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$out"; out=$(realpath "$out")
meet=$(mktemp -d)
test=test/cross_version/two_versions_sync_test.dart
# A version from before a file was moved has it at its old address: the copy of the test there imports that.
older() { # checkout, file now, address now, address before
  [ -f "$1/$2" ] || sed -i "s#'$3'#'$4'#" "$1/$test"
}
for d in "$a" "$b"; do
  [ "$d" -ef "$here" ] && continue
  mkdir -p "$d/test/cross_version" && cp "$here/$test" "$d/$test"
  older "$d" lib/core/spaced_repetition.dart package:notes/core/spaced_repetition.dart package:notes/ai/spaced_repetition.dart
  for f in collab/transport.dart models/canvas_models.dart; do
    older "$d" "packages/notation_content/lib/$f" "package:notation_content/$f" "package:notes/$f"
  done
done
side() { # role, checkout
  cd "$2" && XV_DIR="$meet" XV_ROLE="$1" XV_PAIR="$pair" LD_LIBRARY_PATH="$2/build/linux/x64/debug/bundle/lib" flutter test --no-pub "$test" > "$out/$pair-$1.log" 2>&1
}
side a "$a" & pa=$!
side b "$b" & pb=$!
bad=0
wait $pa || bad=1
wait $pb || bad=1
# then this version opens both libraries, as after an update of the other device
side updated "$here" || bad=1
rm -rf "$meet"
echo "== $pair: $([ $bad = 0 ] && echo 'no problem' || echo 'PROBLEMS')"
grep -h "PROBLEM\|KNOWN\|the versions of\|Error:\|    here: \|    there: " "$out/$pair-a.log" "$out/$pair-b.log" "$out/$pair-updated.log" | cut -c1-900
exit $bad
