"""Does a different prompt make GLM-OCR read German handwriting better? One reading of every truth line per prompt variant.
  python bench_prompt.py REL DATA OUT LANGS VARIANT [VARIANT ...]     (python bench_prompt.py --selftest: position tests, numpy only)
REL: vision.onnx, text.onnx, embeddings.bin (loaded exactly as repick_live.setup does). DATA: truth.json, lines.json, pictures/ (the
app's pictures of ALL lines of lines.json when a variant needs the previous lines; override the folder name with PICS=name).
LANGS: lexicon languages (de,en; repick_live.setup downloads them into OUT, the re-pick itself is not used here).
Each variant writes OUT/results/prompt_<variant>.json (line id -> text, the format of score.py: `python3 -P score.py OUT`) and
OUT/results/prompt_<variant>.conf.json ({'logprob': {id: mean log probability of the written tokens}, 'seconds': {id: s}});
OUT/manifest_prompt.json has the sha256 of the files, the onnxruntime version and the prompt texts. Resumable: a variant whose result
file exists is skipped (progress inside a variant is kept in prompt_<variant>.partial.json). Greedy, no re-pick, 120 tokens at most:
the variant `base` is the app's reading before the re-pick, so it must equal app_base.json (the first 8 lines are compared when it exists).
Variants (name; more can be given as NAME=TEXT, TEXT may hold \\n, {prev1} or {prev2} = the readings of the previous 1 or 2 lines):
  base        'Text Recognition:'                          (today's prompt)
  lang        'Text Recognition (German and English):'
  lang_de     'Text Recognition (German):'
  lang_line   'Text Recognition:\\nLanguage: German'
  lang_word   'Handwritten German text. Text Recognition:'
  prev1/prev2 'Previous lines:\\n<line>\\nText Recognition:'   in the text slot after the picture
  prev1_before/prev2_before   the same text put BEFORE the picture (the picture then starts later in time; see positions)
  lang_prev1  'Previous lines (German and English):\\n<line>\\nText Recognition:'
The previous lines are the lines before in lines.json order of the same note and page; their readings are the base readings
(cached in OUT/results/prompt_ctx.json, also for lines without truth, so their pictures are needed). The first line of a page has no
previous line and gets the plain prompt.
Positions (3-D rope): the prompt is the chat template's ids; text runs count 0,1,2.. on all three rows, the picture's tokens share
the time where it begins and take row/column from the 2x2-merged grid, the text after it goes on from start + the longer side
(glmPromptPositions in lib/ink/glm_ocr.dart; position_ids() below is the same for any text around the picture; --selftest checks it
against the Dart layout of the base prompt and, where torch exists, against glm_parts.text_position_ids).
What GLM-OCR was trained with (model card, ~/hw-bench/models/glm-ocr/README.md, 'Prompt Limited'): exactly two scenarios, document
parsing with the fixed prompts 'Text Recognition:', 'Formula Recognition:', 'Table Recognition:', and information extraction with a strict
JSON schema prompt. The chat template adds nothing else (no system prompt). So free-form prompts (language hints, context) are outside
what it was trained with and are likely ignored or even harmful (the model may copy the context); this benchmark measures it.
Runs on Colab (CPU), never on the laptop."""
import hashlib, json, os, sys, time
import numpy as np

IMG, ENDS = 59280, (59246, 59253)
BEFORE, AFTER = [59248, 59250, 59253, 10, 59256], [59257, 3649, 7404, 49600, 58, 59254, 10]   # the app's glmPromptBefore / glmPromptAfter
BASE = 'Text Recognition:'
VARIANTS = {   # name: (text with {prev} for the previous lines or None, number of previous lines, text before the picture)
    'base': (BASE, 0, False),
    'lang': ('Text Recognition (German and English):', 0, False),
    'lang_de': ('Text Recognition (German):', 0, False),
    'lang_line': ('Text Recognition:\nLanguage: German', 0, False),
    'lang_word': ('Handwritten German text. Text Recognition:', 0, False),
    'prev1': ('Previous lines:\n{prev}\nText Recognition:', 1, False),
    'prev2': ('Previous lines:\n{prev}\nText Recognition:', 2, False),
    'prev1_before': ('Previous lines:\n{prev}\nText Recognition:', 1, True),
    'prev2_before': ('Previous lines:\n{prev}\nText Recognition:', 2, True),
    'lang_prev1': ('Previous lines (German and English):\n{prev}\nText Recognition:', 1, False),
}


def position_ids(types, gh, gw):
    """[3, T] positions for any text around one picture; types: 0 text token, 1 picture token (gh, gw: the merged grid)."""
    pos, cur, i, types = [], 0, 0, list(types)
    while i < len(types):
        j = i
        while j < len(types) and types[j] == types[i]: j += 1
        if types[i] == 0:
            pos.append(np.arange(j - i)[None, :].repeat(3, 0) + cur); cur += j - i
        else:
            assert j - i == gh * gw
            rr = np.arange(gh)[:, None].repeat(gw, 1).reshape(-1); cc = np.arange(gw)[None, :].repeat(gh, 0).reshape(-1)
            pos.append(np.stack([np.full(gh * gw, cur), cur + rr, cur + cc])); cur += max(gh, gw)
        i = j
    return np.concatenate(pos, 1).astype(np.int64)


def selftest():
    for gh, gw in ((1, 5), (2, 36), (3, 3), (4, 1)):
        ids = BEFORE + [IMG] * (gh * gw) + AFTER
        got = position_ids([int(t == IMG) for t in ids], gh, gw)
        # glmPromptPositions (lib/ink/glm_ocr.dart), written the way the Dart code does it
        rows = [[0] * len(ids) for _ in range(3)]; at = 0
        for i in range(len(BEFORE)):
            for r in rows: r[at] = i
            at += 1
        start = len(BEFORE)
        for y in range(gh):
            for x in range(gw):
                rows[0][at], rows[1][at], rows[2][at] = start, start + y, start + x; at += 1
        nxt = start + max(gh, gw)
        for i in range(len(AFTER)):
            for r in rows: r[at] = nxt
            at += 1; nxt += 1
        assert got.tolist() == rows, (gh, gw)
        # text before the picture shifts its start and everything after it
        k = 7; ids2 = BEFORE[:-1] + [1] * k + BEFORE[-1:] + [IMG] * (gh * gw) + AFTER
        g2 = position_ids([int(t == IMG) for t in ids2], gh, gw); s2 = len(BEFORE) + k
        assert g2[0, len(BEFORE) + k] == s2 and g2[1, len(BEFORE) + k + gw] == s2 + 1 if gh > 1 else True
        assert g2[:, -1].tolist() == [s2 + max(gh, gw) + len(AFTER) - 1] * 3 and g2.shape[1] == len(ids2)
        # longer text after the picture: plain counting on
        ids3 = ids + [5] * 10; g3 = position_ids([int(t == IMG) for t in ids3], gh, gw)
        assert (np.diff(g3[:, len(ids) - 1:], axis=1) == 1).all()
    try:
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
        from glm_parts import text_position_ids
    except Exception as e:
        print('(glm_parts not importable here, compared with the Dart layout only:', type(e).__name__, ')'); text_position_ids = None
    if text_position_ids:
        for ids in (BEFORE + [IMG] * 72 + AFTER, BEFORE[:-1] + [1] * 9 + BEFORE[-1:] + [IMG] * 72 + AFTER + [3] * 4):
            t = [int(x == IMG) for x in ids]
            assert (text_position_ids(t, 4, 36) == position_ids(t, 2, 36)).all()
    print('position tests passed')


def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return h.hexdigest()


def parse_variant(v):
    if '=' in v:
        name, text = v.split('=', 1); text = text.replace('\\n', '\n')
        n = 2 if '{prev2}' in text else 1 if '{prev1}' in text else 0
        return name, (text.replace('{prev1}', '{prev}').replace('{prev2}', '{prev}'), n, False)
    return v, VARIANTS[v]


def main():
    REL, DATA, OUT, LANGS, names = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].split(','), sys.argv[5:]
    specs = [parse_variant(v) for v in names]
    os.makedirs(f'{OUT}/results', exist_ok=True)
    import onnxruntime as ort
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import repick_live as rl
    from PIL import Image
    truth = json.load(open(f'{DATA}/truth.json')); ids = sorted(truth)
    order = [l['id'] for l in json.load(open(f'{DATA}/lines.json'))]
    pics = os.environ.get('PICS', 'pictures'); pic = lambda i: f'{DATA}/{pics}/{i}.png'
    json.dump({'onnxruntime': ort.__version__, 'lexicon': LANGS, 'pictures': pics, 'max_tokens': 120,
               'variants': {n: {'text': s[0], 'previous_lines': s[1], 'text_before_picture': s[2]} for n, s in specs},
               'files': {f: sha(f'{REL}/{f}') for f in ('vision.onnx', 'text.onnx', 'embeddings.bin')}},
              open(f'{OUT}/manifest_prompt.json', 'w'), indent=1)
    todo = [(n, s) for n, s in specs if not os.path.exists(f'{OUT}/results/prompt_{n}.json')]
    if not todo: print('all variants done'); return
    rl.setup(REL, OUT, LANGS, 'text.onnx')
    names_ = lambda i: i.split('_')[:2]
    previous = lambda i, n: [j for j in order[:order.index(i)] if names_(j) == names_(i)][-n:] if n else []
    feats = {}

    def read(i, text, before):
        img = Image.open(pic(i)).convert('RGB')
        content = [{'type': 'image', 'image': img}, {'type': 'text', 'text': text}]
        if before: content = content[::-1]
        inp = rl.proc.apply_chat_template([{'role': 'user', 'content': content}], add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
        pid = inp['input_ids'][0].numpy(); g = inp['image_grid_thw'][0].numpy()
        if i not in feats:   # the picture's features do not depend on the prompt: worked out once a line
            feats[i] = rl.vision.run(None, {'pixel_values': inp['pixel_values'].numpy(), 'pos_ids': rl.vision_pos_ids(int(g[1]), int(g[2]))})[0]
        emb = np.stack([rl.row(t) for t in pid]).astype(np.float32); emb[pid == IMG] = feats[i]
        pos = position_ids((pid == IMG).astype(int), int(g[1]) // 2, int(g[2]) // 2)
        st = rl.State({nm: np.zeros((1, 8, 1, 128), np.float32) for nm in rl.names}, np.zeros((1, 1), np.int64), int(pos.max()) + 1, None)
        st = st.feed(emb[None], pos); st.nxt = int(pos.max()) + 1
        res, lps = [], []
        while len(res) < 120:
            lp = rl.logsoftmax(st.logits[0, -1]); t = int(lp.argmax())
            if t in ENDS: break
            res.append(t); lps.append(float(lp[t])); st = st.token(t)
        return rl.tok.decode(res).strip(), (sum(lps) / len(lps) if lps else 0.0), len(pid)

    ctxpath = f'{OUT}/results/prompt_ctx.json'
    ctx = json.load(open(ctxpath)) if os.path.exists(ctxpath) else {}

    def reading(j):   # the base reading of a line (for the context)
        if j not in ctx:
            ctx[j] = read(j, BASE, False)[0]; json.dump(ctx, open(ctxpath, 'w'), ensure_ascii=False, indent=0)
        return ctx[j]

    for name, (text, nprev, before) in todo:
        part = f'{OUT}/results/prompt_{name}.partial.json'
        st = json.load(open(part)) if os.path.exists(part) else {'text': {}, 'logprob': {}, 'seconds': {}}
        t0 = time.time()
        for k, i in enumerate(ids):
            if i in st['text']: continue
            t1 = time.time()
            prompt = text
            if nprev:
                prev = [reading(j).replace('\n', ' ')[:200] for j in previous(i, nprev)]
                prompt = text.replace('{prev}', '\n'.join(prev)) if prev else BASE
            out, lpm, plen = read(i, prompt, before)
            if name == 'base': ctx[i] = out
            st['text'][i], st['logprob'][i], st['seconds'][i] = out, lpm, round(time.time() - t1, 2)
            if k % 10 == 9: json.dump(st, open(part, 'w'), ensure_ascii=False)
            print(f'{name} {k + 1}/{len(ids)} {st["seconds"][i]:.1f} s  {out!r}', flush=True)
        json.dump(ctx, open(ctxpath, 'w'), ensure_ascii=False, indent=0)
        json.dump({'logprob': st['logprob'], 'seconds': st['seconds']}, open(f'{OUT}/results/prompt_{name}.conf.json', 'w'), indent=0)
        json.dump(st['text'], open(f'{OUT}/results/prompt_{name}.json', 'w'), ensure_ascii=False, indent=0)
        if os.path.exists(part): os.remove(part)
        print(f'{name}: {len(ids)} lines in {time.time() - t0:.0f} s', flush=True)
        if name == 'base' and os.path.exists(f'{OUT}/results/app_base.json'):
            ab = json.load(open(f'{OUT}/results/app_base.json'))
            print('base equals app_base on the first 8 lines:', sum(st['text'][i] == ab[i] for i in ids[:8]), 'of 8', flush=True)
    print('bench prompt done', flush=True)


if __name__ == '__main__':
    selftest() if sys.argv[1:] == ['--selftest'] else main()
