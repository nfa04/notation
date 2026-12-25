#!/bin/bash
# qa.sh NAME... : size, length, rate, audio; loudness and true peak; silent and frozen stretches
cd /content/out; one(){ n=$1; p=$(ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,pix_fmt,channels:format=duration,size -of csv=p=0 $n.mp4 | tr '\n' ' ')
l=$(ffmpeg -hide_banner -nostats -i $n.mp4 -af ebur128=peak=true -f null - 2>&1 | grep "I:\|Peak:" | tail -2 | tr -s ' ' | tr '\n' ' ')
s=$(ffmpeg -hide_banner -nostats -i $n.mp4 -af silencedetect=n=-50dB:d=0.7 -vf freezedetect=n=-70dB:d=1.5 -f null - 2>&1 | grep "silence_start\|silence_dur\|freeze_start\|freeze_dur" | sed 's/.*\(silence_[a-z]*\|freeze_[a-z]*\)/\1/' | tr '\n' ' '); echo "$n | $p | $l | $s"; }
for n in "$@"; do one $n & done; wait
