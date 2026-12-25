cd /content; export JOBS=8; ffprobe -v error -show_entries format=duration -of csv=p=0 voice/af_heart_4.wav
python3 facts.py | cut -c1-300; for v in "v4_learn.py music/short_22.mp3" "v2_find.py music/short2_11.mp3" "v1_hero.py music/hero2_22.mp3" "v1v_hero.py"; do python3 $v 2>&1 | grep rendered; done
bash cap.sh v4; bash qa.sh v1 v1_novoice v1v v2 v4; bash cuts.sh v4 5 400 5x1; bash cuts.sh v2 5 400 5x1; bash cuts.sh v1 9 640 3x3; bash cuts.sh v1v 10 400 5x2; ffmpeg -y -loglevel error -i out/v1.wav -ac 1 -ar 16000 -b:a 96k v1mix.mp3; bash web.sh > web.log; echo ALL_DONE
