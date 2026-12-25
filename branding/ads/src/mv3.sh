# mv3.sh SHOT: near-lossless clip of a finished 3D shot, over this machine, unpacked as jpg on nads-cpu
s=$1; cd ~/notation-ads/src; mkdir -p ../work/r3
T=100 ./c.sh nads-gpu "cd /content; ls r3/$s | wc -l; ffmpeg -y -loglevel error -framerate 30 -start_number 1 -i r3/$s/%04d.png -c:v libx264 -preset fast -crf 8 -pix_fmt yuv444p r3_$s.mp4; ls -la r3_$s.mp4 | cut -c20-"
timeout 90 colab download -s nads-gpu /content/r3_$s.mp4 ../work/r3/$s.mp4 | tail -1
timeout 90 colab upload -s nads-cpu ../work/r3/$s.mp4 /content/r3_$s.mp4 | tail -1
T=60 ./c.sh nads-cpu "cd /content; mkdir -p r3/$s; ffmpeg -y -loglevel error -i r3_$s.mp4 -start_number 1 -q:v 1 -qmin 1 r3/$s/%04d.jpg; ls r3/$s | wc -l"
