# web copies: videos under a few MB with a poster frame, pictures as jpg
mkdir -p /content/web; cd /content/out
v(){ ffmpeg -y -loglevel error -i $1.mp4 -c:v libx264 -preset slow -crf $4 -pix_fmt yuv420p -c:a aac -b:a 160k -movflags +faststart /content/web/$2.mp4; ffmpeg -y -loglevel error -ss $3 -i $1.mp4 -frames:v 1 -q:v 3 /content/web/$2.jpg; }
v v1 ink-that-answers 2.6 19 & v v1_novoice ink-that-answers-no-voice 7.4 19 & v v2 find-it 14 19 & v v3 check-it 9 19 & wait
v v4 draw-it-once 13.5 19 & v v5 what-we-know 5 19 & v v6 bumper 4 19 & v v1v ink-that-answers-vertical 3.4 19 & wait
cd /content/pics; for p in P*.png; do case $p in *clean*) ;; *) convert $p -resize '2400x2400>' -quality 88 /content/web/${p%.png}.jpg;; esac; done
ls -la /content/web | cut -c24-; echo WEB_DONE
