# filming copies only: slow filming makes every stroke look like "hold the pen still"; that one gesture is off
for T in /content/notation /content/tree_*; do f=$T/lib/screens/editor_page_tile.dart
python3 - $f <<'P'
import sys; p=sys.argv[1]; s=open(p).read(); a="onLongPressStart: (details) {\n                    if (_stylusDown) {"
if a in s: open(p,'w').write(s.replace(a,a.replace('if (_stylusDown)','if (_stylusDown && false)'))); print('patched',p)
P
done
# filming copies only: one repaint boundary above everything, so that dialogs are in the picture too
for T in /content/notation /content/tree_*; do python3 - $T/lib/main.dart <<'P'
import sys; p=sys.argv[1]; s=open(p).read()
if 'as film;' not in s:
    i=s.index("import 'package:flutter/material.dart'"); s=s[:i]+"import 'package:flutter/material.dart' as film;\n"+s[i:]+"\n/// (filming copy) the whole app under one boundary\nvoid runApp(film.Widget app) => film.runApp(film.RepaintBoundary(child: app));\n"; open(p,'w').write(s); print('boundary',p)
P
done
