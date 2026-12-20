"""The dictionary re-pick as the app would run it, inside the decoding (CPU onnxruntime, the release files):
  python repick_live.py REL DATA OUT LANGS [MARGIN ...]
While reading greedily, the state before each word is kept (the cache is immutable values: keeping is free). When a word ends (a
token that is no part of it, or the end) and the model was unsure of it (a token below log -0.5) and it is no dictionary word, the
dictionary words within 2 edits (1 up to 4 letters; at most 8, the likeliest first) are scored from the kept state: the log
probability of their tokens plus that of the token that ended the word. A word that scores at least the reading minus MARGIN replaces
it, and the reading goes on from there (the rest of the line is read anew after it). Prints CER per margin, the words changed and the
time it costs. Lexicon as repick_eval.py (FrequencyWords 50k, the app's spell check ranks with them; only read)."""
import json, os, re, sys, time, unicodedata, urllib.request
import numpy as np, onnxruntime as ort
from PIL import Image
from rapidfuzz.distance import Levenshtein
from rapidfuzz import process as rf_process
from transformers import AutoProcessor
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
from glm_parts import vision_pos_ids, text_position_ids

IMG, ENDS, LAYERS, UNSURE = 59280, (59246, 59253), 16, -0.5
names = [f'past_key_values.{i}.{kv}' for i in range(LAYERS) for kv in ('key', 'value')]

EXTRA = {}             # (more inputs of every text run: the adapter's lora.L.M.a/b when text_lora.onnx is used)


def setup(rel, out, langs, text_file='text.onnx'):
    """Loads the lexicon (into OUT), the processor and the release files; bench_app_route.py calls it with text_lora.onnx."""
    global lexlist, proc, tok, vision, text, q8, sc, vocab
    os.makedirs(out, exist_ok=True)
    lexicon(out, langs)
    proc = AutoProcessor.from_pretrained('zai-org/GLM-OCR'); tok = proc.tokenizer
    opt = ort.SessionOptions(); opt.intra_op_num_threads = os.cpu_count()
    vision = ort.InferenceSession(f'{rel}/vision.onnx', opt, providers=['CPUExecutionProvider'])
    text = ort.InferenceSession(f'{rel}/{text_file}', opt, providers=['CPUExecutionProvider'])
    raw = np.fromfile(f'{rel}/embeddings.bin', dtype=np.uint8); nrows = 59392
    q8 = raw[:nrows * 1536].view(np.int8).reshape(nrows, 1536); sc = raw[nrows * 1536:].view('<f4')
    vocab = {i: s for s, i in tok.get_vocab().items()}


lex = set()


def lexicon(OUT, LANGS):
    global lexlist
    for code in LANGS:
        path = f'{OUT}/{code}_50k.txt'
        if not os.path.exists(path):
            urllib.request.urlretrieve(f'https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/{code}/{code}_50k.txt', path)
        for line in open(path, encoding='utf-8'):
            w = line.split(' ')[0].strip()
            if len(w) >= 2 and re.fullmatch(r"[\w'-]+", w) and not any(c.isdigit() for c in w):
                lex.add(w.lower())
    lexlist = sorted(lex)


row = lambda i: q8[i].astype(np.float32) * sc[i]

# the bytes of each token (byte-level BPE)
bs = list(range(ord('!'), ord('~') + 1)) + list(range(ord('¡'), ord('¬') + 1)) + list(range(ord('®'), ord('ÿ') + 1))
cs = bs[:]; n = 0
for b in range(256):
    if b not in bs: bs.append(b); cs.append(256 + n); n += 1
unbyte = {chr(c): b for b, c in zip(bs, cs)}
def tbytes(t):
    s = vocab.get(t, '')
    return bytes(unbyte[ch] for ch in s if ch in unbyte) if t < 59246 else b''
wordbyte = lambda b: 48 <= b <= 57 or 65 <= b <= 90 or 97 <= b <= 122 or b in (0x27, 0x2D) or b >= 0x80   # (the app's glmWordByte)


def logsoftmax(x):
    x = x.astype(np.float64); m = x.max(); return x - m - np.log(np.exp(x - m).sum())


def cased(c, like):
    if like.isupper() and len(like) > 1: return c.upper()
    if like[:1].isupper(): return c[:1].upper() + c[1:]
    return c


def candidates(word):
    letters = re.sub(r"^[^\w]+|[^\w]+$", '', word)
    if len(letters) < 3 or not re.fullmatch(r"[^\W\d_]+(?:-[^\W\d_]+)*", letters) or letters.lower() in lex: return []
    found = rf_process.extract(letters.lower(), lexlist, scorer=Levenshtein.distance, limit=8, score_cutoff=1 if len(letters) <= 4 else 2)
    return [word.replace(letters, cased(c, letters)) for c, _, _ in found]


class State:
    def __init__(self, past, mask, nxt, logits):
        self.past, self.mask, self.nxt, self.logits = past, mask, nxt, logits

    def feed(self, e, p):
        mask = np.concatenate([self.mask, np.ones((1, e.shape[1]), np.int64)], 1)
        o = text.run(None, {'inputs_embeds': e, 'position_ids': p[:, None, :], 'attention_mask': mask[:, :-e.shape[1]], **self.past, **EXTRA})
        return State({nm: o[1 + k] for k, nm in enumerate(names)}, mask, self.nxt + (1 if e.shape[1] == 1 else 0), o[0])

    def token(self, t):
        return self.feed(row(t)[None, None], np.full((3, 1), self.nxt, np.int64))


def read(png, margin, log, max_tokens=120):
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': Image.open(png).convert('RGB')}, {'type': 'text', 'text': 'Text Recognition:'}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    ids = inp['input_ids'][0].numpy(); g = inp['image_grid_thw'][0].numpy()
    feats = vision.run(None, {'pixel_values': inp['pixel_values'].numpy(), 'pos_ids': vision_pos_ids(int(g[1]), int(g[2]))})[0]
    emb = np.stack([row(i) for i in ids]).astype(np.float32); emb[ids == IMG] = feats
    pos = text_position_ids((ids == IMG).astype(int), int(g[1]), int(g[2]))
    st = State({nm: np.zeros((1, 8, 1, 128), np.float32) for nm in names}, np.zeros((1, 1), np.int64), int(pos.max()) + 1, None)
    st = st.feed(emb[None], pos); st.nxt = int(pos.max()) + 1
    res, lps = [], []
    word = None            # (state before the word's first token, index of that token in res)
    extra = 0
    while len(res) < max_tokens:
        lp = logsoftmax(st.logits[0, -1]); t = int(lp.argmax())
        b = tbytes(t)
        if word is not None and (t in ENDS or not b or not wordbyte(b[0]) or any(not wordbyte(x) for x in b)):
            # the word ends before t (or inside it: t has a non-word byte; then t also holds what follows)
            ws, at = word; word = None
            wt = res[at:]
            if any(x < UNSURE for x in lps[at:]) and (t in ENDS or not b or not wordbyte(b[0])):   # (a token that holds the end of the word and more is left alone)
                wtext = tok.decode(wt)
                lead = wtext[:len(wtext) - len(wtext.lstrip())]
                cands = candidates(wtext.strip())
                if cands:
                    base = sum(lps[at:]) + lp[t]
                    best = None
                    for c in cands:
                        ct = tok(lead + c, add_special_tokens=False)['input_ids']
                        s2 = ws; score = 0.0
                        for x in ct:
                            score += logsoftmax(s2.logits[0, -1])[x]; s2 = s2.token(x); extra += 1
                        score += logsoftmax(s2.logits[0, -1])[t]
                        if score >= base - margin and (best is None or score > best[0]): best = (score, c, ct, s2)
                    if best is not None:
                        log.append((wtext.strip(), best[1], round(float(best[0] - base), 2)))
                        res = res[:at] + best[2]; lps = lps[:at] + [0.0] * len(best[2])
                        st = best[3]
                        continue      # (the next token is picked anew after the word that was put in)
        if t in ENDS: break
        if word is None and b and any(wordbyte(x) for x in b) and (not res or not tbytes(res[-1]) or not wordbyte(tbytes(res[-1])[-1]) or not wordbyte(b[0])):
            word = (st, len(res))
        res.append(t); lps.append(float(lp[t]))
        st = st.token(t)
    return tok.decode(res).strip(), extra


def norm(t):
    t = unicodedata.normalize('NFC', t)
    t = t.replace('₁', '1').replace('₂', '2').replace('∈', 'ε')
    t = re.sub(r'[→⟶➔➜⇒]|-{1,2}>|–>|—>', '->', t)
    t = t.replace('·', '.').replace('⋅', '.').replace('•', '.').replace('’', "'").replace('–', '-').replace('—', '-')
    t = re.sub(r'\s+', ' ', t).strip(); t = re.sub(r'\s*([:;,.!?)])', r'\1', t); t = re.sub(r'\(\s+', '(', t)
    return t


if __name__ == '__main__':
    REL, DATA, OUT, LANGS = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].split(',')
    MARGINS = [float(x) for x in sys.argv[5:]] or [0.0, 1.0]
    setup(REL, OUT, LANGS)
    truth = json.load(open(f'{DATA}/truth.json')); ids_ = sorted(truth)
    limit = int(os.environ.get('LIMIT', 0)) or None
    ids_ = ids_[:limit]
    results = {}
    for m in [None] + MARGINS:
        got, log, extra, t0 = {}, [], 0, time.time()
        for i in ids_:
            got[i], e = read(f'{DATA}/pictures/{i}.png', -1e9 if m is None else m, log); extra += e
        c = 100 * sum(Levenshtein.distance(norm(truth[i]), norm(got[i])) for i in ids_) / sum(len(norm(truth[i])) for i in ids_)
        ok = sum(norm(truth[i]) == norm(got[i]) for i in ids_)
        name = 'reading' if m is None else f'margin {m}'
        print(f'{name}: CER {c:.1f} %, {ok}/{len(ids_)} exact, {len(log)} words changed, {extra} extra steps, {time.time() - t0:.0f} s', flush=True)
        if log: print('   ', log[:40], flush=True)
        results[name] = got
    json.dump(results, open(f'{OUT}/repick_live.json', 'w'), ensure_ascii=False, indent=0)
    print('repick live done', flush=True)
