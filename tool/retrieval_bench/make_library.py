# Makes library.json: a library of notes with questions whose answer is known, from public sets (facebook/belebele and google/xquad, both
# CC BY-SA 4.0; nothing of anyone's notes). See README.md.
import collections, json, os, random, re, sys, urllib.request
import pandas as pd
out = sys.argv[1]; os.makedirs(out, exist_ok=True); rnd = random.Random(7)
H = 'https://huggingface.co/datasets/'
def get(path, name):
    p = os.path.join(out, name)
    if not os.path.exists(p): urllib.request.urlretrieve(H + path, p + '.part'); os.rename(p + '.part', p)
    return p
norm = lambda t: re.sub(r'\s+', ' ', t).strip()
MIX = {'a': 'o', 'o': 'a', 'n': 'u', 'u': 'n', 'e': 'c', 'c': 'e', 'l': 't', 't': 'l', 'r': 'v', 'v': 'r', 'i': 'j', 'm': 'n', 'h': 'b', 'g': 'y', 's': '5', 'd': 'cl'}
def misread(t):  # about one letter in ten read wrong, lost or doubled, as the reader does on real handwriting
    o = ''
    for ch in t:
        r = rnd.random()
        if ch == ' ' or r > .10: o += ch
        elif r < .07: o += MIX.get(ch, ch)
        elif r < .09: pass
        else: o += ch + ch
    return norm(o)
sentences = lambda t: [s for s in re.split(r'(?<=[.!?])\s+', norm(t)) if s]
def lines(t, width=45):
    cur = ''
    for w in t.split(' '):
        if cur and len(cur) + len(w) > width: yield cur; cur = w
        else: cur = (cur + ' ' + w).strip()
    if cur: yield cur
def page(text, kind):
    """The text as it is kept (blocks), and where each came from in the clean text."""
    text = norm(text)
    if kind == 'ink':
        ls = list(lines(text)); blocks = []; at = 0
        while ls:
            k = rnd.choice([1, 1, 2, 3]); clean = ' '.join(ls[:k]); ls = ls[k:]
            blocks.append((at, at + len(clean), misread(clean))); at += len(clean) + 1
        return blocks
    at = 0; blocks = []; ss = sentences(text); size = 2 if kind == 'boxes' else 99
    for i in range(0, len(ss), size):
        c = ' '.join(ss[i:i + size]); blocks.append((at, at + len(c), c)); at += len(c) + 1
    return blocks
def gold(blocks, kind, a, b):
    """What has to be given for the answer at a..b of the clean text."""
    need = []
    for s, e, t in blocks:
        if e <= a or s >= b: continue
        if kind == 'ink': need.append(t); continue
        x, y = max(a, s) - s, min(b, e) - s
        l = max([m.end() for m in re.finditer(r'[.!?]\s+', t[:x])] + [0]); r = re.search(r'[.!?](\s|$)', t[y:]); r = y + r.start() if r else len(t)
        need.append(t[max(l, x - 30):min(r, y + 30)].strip())
    return need
starts = lambda blocks: [s[:40] for _, _, t in blocks for s in (sentences(t) if len(t) > 160 else [t]) if len(s) >= 15]
def topic(text, used):
    c = collections.Counter(w for w in re.findall(r'(?<=[a-zäöüß,] )([A-ZÄÖÜ][a-zäöüß]{4,})', text))
    for w, _ in c.most_common():
        if w not in used: used.add(w); return w
notes, qs, off, courses = [], [], [], []
KIND = ['document', 'boxes', 'pdf', 'ink']; used = set(); ki = 0
X = {l: pd.read_parquet(get(f'google/xquad/resolve/main/xquad.{l}/validation-00000-of-00001.parquet', f'x{l}.parquet')) for l in ('en', 'de')}
order = {l: list(dict.fromkeys(X[l].context)) for l in X}
narts = len(order['en']) // 5  # (240 paragraphs, five of each of 48 articles, in the same order in both languages)
for art in range(narts):
    lang = 'en' if art % 2 == 0 else 'de'; ctx = order[lang][art * 5:art * 5 + 5]; rows = X[lang][X[lang].context.isin(ctx)]
    if art >= narts - 6:
        off += [{'q': r.question, 'lang': lang} for r in rows.itertuples()]; continue
    name = topic(' '.join(ctx), used); course = (art // 2) % 2 == 0; ids = []
    for i, c in enumerate(ctx):
        if course or i == 0:
            kind = KIND[ki % 4]; ki += 1; n = {'id': f'x{len(notes)}', 'title': f'Lecture {i + 1}' if course else name, 'folder': name if course else None, 'kind': kind, 'pages': []}; notes.append(n); ids.append(n['id'])
        b = page(c, kind); n['pages'].append([t for _, _, t in b]); at = 0 if kind == 'document' else len(n['pages']) - 1; clean = norm(c)
        for r in rows[rows.context == c].itertuples():
            ans = norm(r.answers['text'][0]); k = clean.find(ans, max(0, int(r.answers['answer_start'][0]) - 5))
            if k >= 0: qs.append({'type': 'fact', 'q': r.question, 'lang': lang, 'note': n['id'], 'page': at, 'kind': kind, 'need': gold(b, kind, k, k + len(ans))})
        n.setdefault('starts', []).append(starts(b))
    courses.append({'topic': name, 'lang': lang, 'folder': name if course else None, 'notes': ids})
C = {'en': 'eng_Latn', 'de': 'deu_Latn', 'fr': 'fra_Latn', 'es': 'spa_Latn', 'it': 'ita_Latn'}; L = list(C)
B = {l: [json.loads(x) for x in open(get(f'facebook/belebele/resolve/main/data/{C[l]}.jsonl', f'{l}.jsonl'))] for l in L}
key = lambda r: (r['link'], r['question_number']); byKey = {l: {key(r): r for r in B[l]} for l in L}
passages = list(dict.fromkeys(r['flores_passage'] for r in B['en'])); rnd.shuffle(passages); held = set(passages[:88]); idOf = {}
for i, p in enumerate(passages[88:]):
    l = L[i % 5]; r0 = next(r for r in B['en'] if r['flores_passage'] == p); own = byKey[l].get(key(r0))
    if not own: continue
    kind = KIND[ki % 4]; ki += 1; b = page(own['flores_passage'], kind)
    n = {'id': f'b{len(notes)}', 'title': f'Reading {i + 1}', 'folder': f'Readings {l}', 'kind': kind, 'pages': [[t for _, _, t in b]], 'starts': [starts(b)]}; notes.append(n)
    for r in B['en']:
        if r['flores_passage'] != p: continue
        for ql in L:
            q = byKey[ql].get(key(r))
            if q and (ql == l or ql == L[(i // 5 + 1 + L.index(l)) % 5]): qs.append({'type': 'same' if ql == l else 'cross', 'q': q['question'], 'lang': ql, 'note': n['id'], 'page': 0, 'kind': kind, 'need': []})
rnd.shuffle(qs); rnd.shuffle(off)
pick = lambda t, n: [q for q in qs if q['type'] == t][:n]
Q = pick('fact', 400) + pick('same', 200) + pick('cross', 200) + [dict(o, type='off') for o in off[:120]]
for c in courses:
    if c['folder']: Q.append({'type': 'course', 'q': 'Summarise this course' if c['lang'] == 'en' else 'Fasse diesen Kurs zusammen', 'folder': c['folder'], 'notes': c['notes'], 'lang': c['lang']})
    Q.append({'type': 'subject', 'q': f"Give me an overview of my notes on {c['topic']}" if c['lang'] == 'en' else f"Gib mir eine Zusammenfassung meiner Notizen zu {c['topic']}", 'notes': c['notes'], 'lang': c['lang']})
for l in ('en', 'de'):
    cs = [c for c in courses if c['lang'] == l]
    for a, b in zip(cs, cs[1:] + cs[:1]): Q.append({'type': 'compare', 'q': (f"Compare {a['topic']} with {b['topic']}" if l == 'en' else f"Vergleiche {a['topic']} mit {b['topic']}"), 'sides': [a['notes'], b['notes']], 'lang': l})
for i, q in enumerate(Q): q['id'] = i
json.dump({'notes': notes, 'questions': Q, 'held': [[r['flores_passage'], r['question']] for l in L for r in B[l] if byKey['en'].get(key(r), {}).get('flores_passage') in held]}, open(os.path.join(out, 'library.json'), 'w'))
print(len(notes), 'notes', collections.Counter(n['kind'] for n in notes), collections.Counter(q['type'] for q in Q), 'held', len(held))
assert len({n['id'] for n in notes}) == len(notes) and all(q['need'] and all(q['need']) for q in Q if q['type'] == 'fact')
