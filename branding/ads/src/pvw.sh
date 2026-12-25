# pvw.sh SHOT:F1,F2.. ... : small previews tiled
cd /content; rm -rf pv; mkdir -p pv/all; i=0
for a in "$@"; do s=${a%%:*}; for f in $(tr , ' ' <<<${a#*:}); do blender/blender -b -P scene3d.py -- $s /content/pv/$s 960 540 48 $f $f 1 > pv/log_$s 2>&1; cp pv/$s/$(printf %04d $f).png pv/all/$(printf %02d $i).png; i=$((i+1)); done; done
ffmpeg -y -loglevel error -framerate 1 -i pv/all/%02d.png -vf "tile=2x$(( (i+1)/2 ))" -frames:v 1 -q:v 3 look.jpg; echo PVW $i
