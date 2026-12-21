"""Where do the reader's errors come from?
  python3 -P error_breakdown.py BENCH_DIR [READING_A READING_B ...]
BENCH_DIR holds truth.json, lines.json, results/NAME.json (+ NAME.conf.json {'logprob': {id: mean token log prob}}).
Prints (1) wrong lines by error class (share of character errors), (2) errors by line language, (3) how well the
mean log prob separates right from wrong lines, (4) the ceiling of re-reading with other pen widths / picture heights.
Reads only the paths given; contains no text of its own."""
import difflib, json, os, re, sys, unicodedata
from collections import defaultdict
from rapidfuzz.distance import Levenshtein as L

D = sys.argv[1]; NAMES = sys.argv[2:] or ['app_base', 'app_lora_p4']
truth = json.load(open(f'{D}/truth.json')); lines = {x['id']: x for x in json.load(open(f'{D}/lines.json'))}
def res(n): return json.load(open(f'{D}/results/{n}.json'))
def conf(n):
    p = f'{D}/results/{n}.conf.json'
    return json.load(open(p))['logprob'] if os.path.exists(p) else None

def norm(t):   # same as score.py without -l
    t = unicodedata.normalize('NFC', t)
    t = t.replace('₁', '1').replace('₂', '2').replace('∈', 'ε')
    t = re.sub(r'[→⟶➔➜⇒]|-{1,2}>|–>|—>', '->', t)
    t = t.replace('·', '.').replace('⋅', '.').replace('•', '.').replace('’', "'").replace('–', '-').replace('—', '-')
    t = re.sub(r'\s+', ' ', t).strip()
    t = re.sub(r'\s*([:;,.!?)])', r'\1', t)
    return re.sub(r'\(\s+', '(', t)

def loose(t):  # notation-blind form
    t = norm(t)
    t = re.sub(r'\\(?:right|long)?rightarrow|\\to\b', '->', t)
    t = re.sub(r'\\[()]|\$', '', t)
    t = re.sub(r'[_^]\{([^{}]*)\}', r'\1', t)
    t = re.sub(r'\\(?:cdot|times)', '.', t)
    t = t.replace('ß', 'ss')
    t = re.sub(r'\s*->\s*', '->', t); t = re.sub(r'\s+', '', t)
    return t[:1].casefold() + t[1:]

def cer(ids, rd):
    e = n = 0
    for i in ids:
        g = norm(truth[i]); e += L.distance(g, norm(rd[i])); n += len(g)
    return e / n
def right(i, rd): return norm(truth[i]) == norm(rd[i])

GER = set('der die das und ist nicht mit von zu den dem ein eine für auf wird werden bei als auch nur oder wenn dann aus nach über wir man sich es im am zum zur sind kann hat hier noch'.split())
def kind(t):
    letters = sum(c.isalpha() for c in t); n = max(1, len(t))
    if letters / n < 0.55: return 'maths'
    w = re.findall(r'[a-zäöüß]+', t.lower())
    if re.search('[äöüß]', t.lower()) or any(x in GER for x in w) or any(x.endswith(('ung', 'keit', 'ion', 'lich')) and not x.endswith('ation') for x in w): return 'German'
    return 'English'

VOCAB = {w.lower() for t in truth.values() for w in re.findall(r'[A-Za-zÄÖÜäöüß]{4,}', t)}
for p in ('/usr/share/dict/words', '/usr/share/dict/american-english'):
    if os.path.exists(p): VOCAB |= {w.strip().lower() for w in open(p, errors='ignore') if len(w.strip()) >= 4}

EN_SUFFIX = ('tion', 'ing', 'ness', 'ment', 'ity', 'ly', 'ous', 'ble', 'ical', 'ize', 'ise')
def english_like(x, y):
    # the reading looks English where the truth word does not: an English suffix the truth lacks, a k/z -> c/s swap, or a known word
    xl, yl = x.lower(), y.lower()
    if yl.endswith(EN_SUFFIX) and not xl.endswith(EN_SUFFIX): return True
    if xl.replace('k', 'c').replace('z', 's') == yl.replace('k', 'c').replace('z', 's'): return True
    return yl in VOCAB and xl not in VOCAB

CP = []
def classify(i, rd):
    """Returns {class: char errors}, list of (truth word, read word) for class b."""
    g, p = norm(truth[i]), norm(rd[i]); tot = L.distance(g, p)
    if loose(g) == loose(p): return {'a notation only': tot}, []
    CP.clear(); gw, pw = g.split(), p.split(); out = defaultdict(int); pairs = []
    multi = len(lines[i]['chunks']) > 1
    for op, a0, a1, b0, b1 in difflib.SequenceMatcher(None, gw, pw, autojunk=False).get_opcodes():
        if op == 'equal': continue
        A, B = gw[a0:a1], pw[b0:b1]; d = L.distance(' '.join(A), ' '.join(B))
        if len(A) == len(B):
            for x, y in zip(A, B):
                dd = L.distance(x, y)
                if loose(x) == loose(y): out['a notation only'] += dd
                elif len(x) >= 4 and x.lower() != y.lower() and re.fullmatch(r'[A-Za-zÄÖÜäöüß]+', y) and L.distance(x.lower(), y.lower()) <= max(3, len(x) // 2) and english_like(x, y):
                    out['b language correction'] += dd; pairs.append((x, y))
                else: out['c misread letters'] += dd; CP.append((x, y))
        elif op in ('delete', 'insert') or abs(len(A) - len(B)) >= 1 and (not A or not B):
            out['d words missing/extra' + (' (multi-chunk)' if multi else ' (single chunk)')] += d
        else:
            out['e other (word count changes)'] += d
    s = sum(out.values())
    if s != tot and s: # alignment of spaces differs slightly: rescale to the true line total
        for k in out: out[k] = out[k] * tot / s
    elif not s: out['e other (word count changes)'] += tot
    return dict(out), pairs

def section1(name):
    rd = res(name); ids = [i for i in truth if i in rd]
    wrong = [i for i in ids if not right(i, rd)]
    print(f'\n=== 1. {name}: {len(wrong)} wrong of {len(ids)} lines, CER {cer(ids, rd)*100:.1f} % ===')
    cpairs = []; sh = defaultdict(float); cnt = defaultdict(int); allpairs = []
    for i in wrong:
        c, pr = classify(i, rd); allpairs += pr; cpairs += list(CP)
        for k, v in c.items(): sh[k] += v
        cnt[max(c, key=c.get)] += 1
    T = sum(sh.values()) or 1
    print(f"{'class':42}{'char errors':>12}{'share':>8}{'lines (main class)':>20}")
    for k in sorted(sh): print(f'{k:42}{sh[k]:>12.0f}{sh[k]/T*100:>7.1f}%{cnt[k]:>20}')
    print('class b word pairs (truth -> read), check by eye:'); print('  ' + '; '.join(f'{a}->{b}' for a, b in allpairs) if allpairs else '  none')
    print('class c word pairs:'); print('  ' + '; '.join(f'{a}->{b}' for a, b in cpairs))
    # 2
    print(f'-- 2. by line language ({name})')
    g = defaultdict(lambda: [0, 0, 0, 0])
    for i in ids:
        k = kind(truth[i]); g[k][0] += 1; g[k][1] += not right(i, rd); g[k][2] += L.distance(norm(truth[i]), norm(rd[i])); g[k][3] += len(norm(truth[i]))
    print(f"{'kind':10}{'lines':>6}{'wrong':>7}{'CER':>8}{'share of all char errors':>26}")
    TE = sum(v[2] for v in g.values()) or 1
    for k, v in g.items(): print(f'{k:10}{v[0]:>6}{v[1]:>7}{v[2]/v[3]*100:>7.1f}%{v[2]/TE*100:>25.1f}%')
    ch = defaultdict(lambda: [0, 0, 0, 0])
    for i in ids:
        k = 'multi-chunk' if len(lines[i]['chunks']) > 1 else 'single chunk'
        ch[k][0] += 1; ch[k][1] += not right(i, rd); ch[k][2] += L.distance(norm(truth[i]), norm(rd[i])); ch[k][3] += len(norm(truth[i]))
    for k, v in ch.items(): print(f'{k:12}{v[0]:>6} lines {v[1]:>4} wrong CER {v[2]/v[3]*100:.1f} %')

def section3():
    c = conf('g_pen045'); rd = res('g_pen045'); ids = [i for i in truth if i in rd and c and i in c]
    print('\n=== 3. confidence (g_pen045 = today) ===')
    ok = [c[i] for i in ids if right(i, rd)]; bad = [c[i] for i in ids if not right(i, rd)]
    mean = lambda x: sum(x) / max(1, len(x))
    print(f'right lines {len(ok)}, mean logprob {mean(ok):.3f}; wrong lines {len(bad)}, mean {mean(bad):.3f}')
    pos = sum(1 for a in bad for b in ok if a < b) + 0.5 * sum(1 for a in bad for b in ok if a == b)
    print(f'AUC (a wrong line has lower logprob than a right one): {pos/max(1, len(ok)*len(bad)):.3f}')
    print(f"{'unsure if < t':16}{'flagged':>8}{'of them wrong':>15}{'precision':>10}{'wrong caught':>14}{'char errors caught':>20}")
    TE = sum(L.distance(norm(truth[i]), norm(rd[i])) for i in ids) or 1
    for t in (-0.05, -0.1, -0.2, -0.3, -0.5, -0.8):
        f = [i for i in ids if c[i] < t]; w = [i for i in f if not right(i, rd)]
        ce = sum(L.distance(norm(truth[i]), norm(rd[i])) for i in w)
        print(f'{t:<16}{len(f):>8}{len(w):>15}{len(w)/max(1, len(f))*100:>9.0f}%{len(w)/max(1, len(bad))*100:>13.0f}%{ce/TE*100:>19.0f}%')

def ceiling(names, base, label):
    cs = [conf(n) for n in names]
    if any(x is None for x in cs):
        print(f'\n=== 4. {label}: no confidence files for {[n for n, x in zip(names, cs) if x is None]}; skipped (oracle only) ==='); cs = None
    rds = [res(n) for n in names]; ids = [i for i in truth if all(i in r for r in rds)]
    print(f'\n=== 4. ceiling of re-reading ({label}), {len(ids)} lines ===')
    def row(t, pick, reread):
        e = n = ok = 0
        for i in ids:
            r = rds[pick(i)]; g = norm(truth[i]); e += L.distance(g, norm(r[i])); n += len(g); ok += right(i, r)
        print(f'{t:52}{e/n*100:>7.1f}%{ok:>8}{reread:>10}')
    print(f"{'strategy':52}{'CER':>8}{'exact':>8}{'re-read':>10}")
    b = names.index(base)
    row(f'today ({base}) only', lambda i: b, 0)
    for n in names: 
        k = names.index(n)
        if k != b: row(f'{n} only', lambda i, k=k: k, 0)
    if cs:
        row('(a) all lines, most confident', lambda i: max(range(len(names)), key=lambda k: cs[k][i]), len(ids))
        for t in (-0.1, -0.2, -0.3, -0.5):
            low = [i for i in ids if cs[b][i] < t]
            row(f'(b) re-read only if {base} logprob < {t}', lambda i: max(range(len(names)), key=lambda k: cs[k][i]) if cs[b][i] < t else b, len(low))
    def oracle(i):
        return min(range(len(names)), key=lambda k: (L.distance(norm(truth[i]), norm(rds[k][i])), k != b))
    row('(c) oracle best per line', oracle, len(ids))

for n in NAMES: section1(n)
section3()
ceiling(['g_pen03', 'g_pen045', 'g_pen065'], 'g_pen045', 'pen widths')
ceiling(['res_r10', 'res_r12'], 'res_r10', 'picture height rows 10 vs 12')
