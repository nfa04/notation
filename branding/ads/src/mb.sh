cd /content; rm -rf mb; mkdir -p mb/a
s=$(date +%s); blender/blender -b -P scene3d.py -- macro /content/mb/a 640 360 32 66 73 1 > mb/a.log 2>&1; echo "8 frames in $(( $(date +%s)-s )) s"
ffmpeg -y -loglevel error -framerate 1 -start_number 66 -i mb/a/%04d.png -vf tile=4x2 -frames:v 1 -q:v 3 look.jpg; echo MB_DONE
