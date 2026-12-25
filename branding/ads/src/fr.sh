#!/bin/bash
# frames taken so far by each running clip
for p in $(pgrep -x ffmpeg); do a=$(tr '\0' ' ' < /proc/$p/cmdline); s=$(echo "$a" | grep -o "[0-9]\{4\}x[0-9]\{4\}" | head -1); [ -z "$s" ] && continue; w=${s%x*}; h=${s#*x}; r=$(awk '/rchar/{print $2}' /proc/$p/io); echo "$(echo $a | grep -o 'clips/.*mp4') $((r/(w*h*4))) frames"; done
