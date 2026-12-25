cd /content; for c in "$@"; do mkdir -p scr/$c; ffmpeg -y -loglevel error -i clips/$c.mp4 scr/$c/%04d.png; ls scr/$c | wc -l; done
