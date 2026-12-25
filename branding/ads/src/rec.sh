#!/bin/bash
# rec.sh SCENE [DARK] : films one scene in its own library
export PATH=/content/flutter/bin:$PATH SCENE=$1 DARK=${2:-0}
D=/content/run/$1$DARK; rm -rf $D; mkdir -p $D/data /content/clips
cat > $D/bus.conf <<B
<busconfig><type>session</type><listen>unix:path=$D/bus</listen><auth>EXTERNAL</auth><policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
B
pkill -9 -f "$D/bus" 2>/dev/null; dbus-daemon --config-file=$D/bus.conf --fork; export SMOKE_TAG=SMOKE_TAG_$1${2:-0}
cd ${3:-/content/notation}
DBUS_SESSION_BUS_ADDRESS=unix:path=$D/bus XDG_DATA_HOME=$D/data SMOKE_DIR=$D SMOKE_REPO=$PWD OUT=/content/clips timeout 25m xvfb-run -a -s '-screen 0 1280x800x24' flutter test integration_test/ad_record_test.dart -d linux --name record > /content/rec_$1$DARK.log 2>&1
echo REC_EXIT $? >> /content/rec_$1$DARK.log
