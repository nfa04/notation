cd /content; i=0; a=""; for s in macro wide sketch dark; do for f in $(ls pv/$s | grep png); do cp pv/$s/$f /content/pv/$(printf "g%02d.png" $i); i=$((i+1)); done; done
ffmpeg -y -loglevel error -framerate 1 -i pv/g%02d.png -vf tile=3x4 -frames:v 1 -q:v 3 look.jpg
