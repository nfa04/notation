cd /content; export JOBS=${JOBS:-3}
python3 v5_know.py music/calm_33.mp3 && python3 v6_bumper.py music/short_11.mp3; echo FIN_DONE $?
