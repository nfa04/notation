cd /content; while ! grep -q ST_DONE st4.log; do sleep 3; done
blender/blender -b -P scene3d.py -- key /content/st/key 3840 2160 220 1 1 1 > st/key.log 2>&1; cp st/key/0001.png st/key2.png; blender/blender -b -P scene3d.py -- p_dark /content/st/p_dark2 3840 2160 220 1 1 1 > st/pd.log 2>&1;  cp st/p_dark2/0001.png st/p_dark.png; cp st/p_macro/0001.png st/p_macro.png; echo STILLS_OK
while ! grep -q R3_DONE r3.log; do sleep 5; done
for a in "vmacro 165" "vwide 130" "vdark 210"; do set -- $a; mkdir -p r3/$1; f=$(ls r3/$1 | wc -l); [ $f -lt $2 ] && blender/blender -b -P scene3d.py -- $1 /content/r3/$1 1080 1920 64 $((f+1)) $2 1 > r3_$1.log 2>&1; echo "$1 done"; done; echo Q_DONE
