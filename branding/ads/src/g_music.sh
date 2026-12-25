cd /content; pip install -q uv
git clone -q --depth 1 https://github.com/ace-step/ACE-Step-1.5.git ace; cd ace; head -5 LICENSE; ls; uv sync -q; echo ACE_DONE $?
