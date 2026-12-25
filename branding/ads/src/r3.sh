# r3.sh SHOT FRAMES... : the hero shots at full size, one after the other; finished frames are kept
cd /content; while [ $# -gt 0 ]; do s=$1; n=$2; shift 2; mkdir -p r3/$s; t=$(date +%s); f=$(ls r3/$s | wc -l); [ $f -lt $n ] && blender/blender -b -P scene3d.py -- $s /content/r3/$s 1920 1080 ${SPP:-72} $((f+1)) $n 1 > r3_$s.log 2>&1; echo "$s $n frames $(( $(date +%s)-t )) s"; done; echo R3_DONE
