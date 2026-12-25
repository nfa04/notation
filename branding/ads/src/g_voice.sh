cd /content; uv --version >/dev/null 2>&1 || pip install -q uv; apt-get install -y -qq espeak-ng >/dev/null 2>&1
uv venv -q /content/tts --python 3.12; uv pip install -q --python /content/tts/bin/python kokoro soundfile faster-whisper
for r in hexgrad/Kokoro-82M ACE-Step/Ace-Step1.5; do echo "== $r"; curl -sSfL https://huggingface.co/$r/raw/main/README.md | sed -n 1,14p; done; echo VOICE_DONE $?
