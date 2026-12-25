# score.py [even|odd] NAME=FILE NAME=FILE...: the table, and for each against the first the difference with a 95 % range (the same questions, resampled).
import json, sys
half = sys.argv.pop(1) if sys.argv[1] in ('even', 'odd') else None  # (to choose a setting on one half of the questions and report the other)
import numpy as np
runs = {a.split('=')[0]: [json.loads(l) for l in open(a.split('=', 1)[1])] for a in sys.argv[1:]}
M = [('fact', 'hit', 'answer reaches the model'), ('fact', 'link', 'its link is right and clear'), ('same', 'most', 'right passage, same language'), ('cross', 'most', 'right passage, other language'),
     ('same', 'note', 'any line of it, same language'), ('cross', 'note', 'any line of it, other language'),
     ('course', 'covered', 'course: notes covered'), ('subject', 'covered', 'subject: notes covered'), ('subject', 'pages', 'subject: share of its text'), ('compare', 'both', 'comparison: both sides'),
     ('off', 'none', 'nothing given when nothing fits'), ('off', 'told', 'nothing given, or told it may not fit'), ('fact', 'told', 'the same though the notes answer it'), ('cold', 'hit', 'answer reaches, notes not read yet')]
first = next(iter(runs)); rng = np.random.default_rng(1)
def pick(rs, t, room, k, f=lambda r: True): return {r['id']: float(r['sources'] == 0 if k == 'none' else r['sources'] == 0 or bool(r.get('weak')) if k == 'told' else r['share'] >= .5 if k == 'most' else r.get(k) or 0) for r in rs if r['type'] == t and r['room'] == room and f(r) and (half is None or r['id'] % 2 == (half == 'odd'))}
def row(t, k, room, name, f=lambda r: True):
    v = {n: pick(rs, t, room, k, f) for n, rs in runs.items()}
    if not v[first]: return
    ids = list(v[first]); a = np.array([v[first][i] for i in ids]); s = f'{room:6} {name:38} n={len(ids):4} {first} {100*a.mean():5.1f}'
    for n in runs:
        if n == first: continue
        d = np.array([v[n][i] for i in ids]) - a; b = d[rng.integers(0, len(d), (4000, len(d)))].mean(1) * 100
        s += f' | {n} {100*(a + d).mean():5.1f} ({100*d.mean():+.1f}, {np.percentile(b, 2.5):+.1f}..{np.percentile(b, 97.5):+.1f})'
    print(s)
for room in (3500, 48000):
    for t, k, name in M: row(t, k, room, name)
    for kind in ('document', 'boxes', 'pdf', 'ink'): row('fact', 'hit', room, '  answer reaches: ' + kind, lambda r: r['kind'] == kind)
    for t in ('same', 'cross'): row(t, 'most', room, f'  handwriting, {t} language', lambda r: r['kind'] == 'ink')
for n, rs in runs.items():
    q = [r for r in rs if 'ms' in r]; print(n, rs[0], 'errors', sum(bool(r['error']) for r in q), 'ms median/95%', *(f"{t} {np.percentile([r['ms'] for r in q if (r['type'] == 'cold') == (t == 'cold')], [50, 95]).round()}" for t in ('usual', 'cold') if any((r['type'] == 'cold') == (t == 'cold') for r in q)))
