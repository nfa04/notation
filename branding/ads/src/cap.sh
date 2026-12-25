# cap.sh NAME: joins NAME again with its peaks held lower
cd /content/out; ffmpeg -y -loglevel error -i $1_mute.mp4 -i $1.wav -map 0:v -map 1:a -c:v copy -af "aresample=192000,alimiter=limit=0.71:attack=2:release=60:level=false,aresample=48000" -c:a aac -b:a 256k -shortest -movflags +faststart $1.mp4
