#!/bin/bash
# go.sh SCENE... : stop my running recordings of these scenes, put the newest recorder in place, film them side by side
cd /content; cmp -s ad_record_test.dart notation/integration_test/ad_record_test.dart || cp ad_record_test.dart notation/integration_test/
python3 strokes.py | tail -1
# one build shared by all, then the scenes run from copies of the tree so that flutter test does not wait on its own lock
for s in "$@"; do n=${s%:*}; d=0; [[ $s == *:* ]] && d=${s#*:}
  pkill -9 -f "tree_$n$d/build/linux" ; pkill -9 -f "/content/run/$n$d/"; [ -f rec_$n$d.pid ] && kill -9 -- -$(cat rec_$n$d.pid) 2>/dev/null
  T=/content/tree_$n$d; [ -d $T/build/linux ] || { cp -r notation $T; rm -rf $T/build/linux; }; cp ad_record_test.dart $T/integration_test/
  ln -sfn /content/flutter /content/fl_$n$d
  setsid nohup bash rec.sh $n $d $T > /dev/null 2>&1 < /dev/null &
  echo $! > rec_$n$d.pid; sleep 1
done; echo "started $*"
