# cuts.sh NAME N W COLS: N frames spread over the video, at width W -> out/NAME_cuts.jpg
cd /content/out; d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 $1.mp4)
ffmpeg -y -loglevel error -i $1.mp4 -vf "fps=$2/$d,scale=$3:-1,tile=$4" -frames:v 1 -q:v 3 $1_cuts.jpg; echo $1 $d
