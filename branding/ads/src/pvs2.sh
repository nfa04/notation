cd /content; rm -rf ps; mkdir -p ps/all; for a in "key 960 540" "p_dark 960 540" "p_macro 540 960"; do set -- $a; blender/blender -b -P scene3d.py -- $1 /content/ps/$1 $2 $3 48 1 1 1 > ps/$1.log 2>&1; done
ffmpeg -y -loglevel error -i ps/key/0001.png -i ps/p_dark/0001.png -i ps/p_macro/0001.png -filter_complex "[0][1]vstack[a];[2]scale=-1:1080[b];[a][b]hstack" -q:v 3 look.jpg; echo PS_DONE
