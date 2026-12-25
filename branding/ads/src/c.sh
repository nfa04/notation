#!/bin/bash
# c.sh SESSION 'cmd' : short shell command on a Colab session; retries when the connection is lost (commands must be safe to repeat)
for i in 1 2 3; do
out=$(python3 - "$2" <<'P' | timeout ${T:-35} colab exec -s "$1" --timeout ${T:-35} 2>&1
import sys
print("import subprocess as _s\n_r=_s.run(%r,shell=True,executable='/bin/bash',capture_output=True,text=True)\nprint((_r.stdout+_r.stderr)[-12000:]); print('__END__')" % sys.argv[1])
P
)
if grep -q __END__ <<<"$out"; then grep -v __END__ <<<"$out"; exit 0; fi
done
echo "C.SH FAILED: $(tail -1 <<<"$out")"; exit 1
