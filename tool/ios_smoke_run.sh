#!/bin/bash
# Runs the iOS smoke test on one simulator with a watchdog: usage  tool/ios_smoke_run.sh <simulator id> <log file> [attempt minutes] [attempts]
# Why: on the macOS runners the Flutter tool sometimes never attaches to the app it started in the simulator (the app sits idle with its
# Dart VM service listening and no UI thread, seen on 5a5d6a1 as well as on later commits, so it is not the app's code). Nothing then
# ever ends, so an attempt that makes no end in time is stopped, the app is terminated and the test is started again.
id="$1"; log="$2"; minutes="${3:-15}"; attempts="${4:-2}"
for n in $(seq 1 "$attempts"); do
  echo "ios-smoke: attempt $n of $attempts on $id (at most $minutes minutes)"
  flutter test integration_test/ios_smoke_test.dart -d "$id" -v > "$log.$n" 2>&1 &
  pid=$!
  rm -f "$log.stopped"
  ( sleep $((minutes * 60)); echo "ios-smoke: attempt $n made no end in $minutes minutes, stopping it"; touch "$log.stopped"; pkill -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null ) &
  dog=$!
  wait "$pid"; code=$?
  kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
  cat "$log.$n" >> "$log"
  # the readable part of the attempt (the verbose log of the tool is in the file)
  grep -v "^\[ *[0-9+]*ms\]\|^\[ *+[0-9]" "$log.$n" | grep "IOS-SMOKE\|All tests passed\|tests passed\|Some tests failed\|Error\|Exception" | tail -n 40
  if [ "$code" -eq 0 ]; then exit 0; fi
  echo "ios-smoke: attempt $n ended with code $code"
  xcrun simctl terminate "$id" io.github.nfa04.notation 2>/dev/null || true
  # a failed test (not a stopped one) is a real failure: only a stopped attempt is tried again
  if [ ! -e "$log.stopped" ]; then exit "$code"; fi
done
exit 1
