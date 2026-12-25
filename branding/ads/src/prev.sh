cd /content; mkdir -p pv; rm -f pv/*
for s in macro wide sketch dark; do for f in 1 75 135; do mkdir -p pv/$s; done; /content/blender/blender -b -P scene3d.py -- $s /content/pv/$s 640 360 32 1 135 67 > pv/$s.log 2>&1; done; echo PV_DONE
