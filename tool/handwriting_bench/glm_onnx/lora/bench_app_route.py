"""The personal adapter the way the app makes and uses it, scored on held-out lines: a reproducible benchmark.
  python bench_app_route.py REL TS DATA FOLDS OUT LANGS
REL: vision.onnx, text.onnx, text_lora.onnx, embeddings.bin. TS: train_step.onnx + .data (the 4-bit checkpointed graph the app
downloads). DATA: truth.json + pictures/. FOLDS: a JSON list of lists of line ids (each list is read held-out once; spike.py's folds,
so the PyTorch numbers compare). LANGS: lexicon languages of the re-pick (de,en).
Training is what lib/ink/glm_adapter_trainer.dart does: picture features worked out once (no augmentation), A uniform +-1/sqrt(in),
B zero, Adam lr 1e-4, 4 lines a step, PASSES passes; it is scored after the passes in AT. Each setting is written as
OUT/results/NAME.json (line id -> text), the format of score.py (`python3 -P score.py OUT`), and OUT/manifest.json records the
checksums of the files, the onnxruntime version and the settings, so a run can be repeated and compared.
With AUG=K each training line is worked out K times, slightly turned and shifted (spike.py's augmentation), and pass p uses picture
(p - 1) % K; its settings are named app_lora_augK_pN.
Settings: app_base (released text.onnx), app_base_repick1 (+ dictionary re-pick, margin 1), app_lora_pN and app_lora_pN_repick1.
Greedy decoding and seeded order: the same files give the same texts. Runs on Colab, never on the laptop."""
import hashlib, json, math, os, random, sys, time
import numpy as np, onnxruntime as ort
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import repick_live as rl
from glm_parts import text_position_ids

REL, TS, DATA, FOLDS, OUT, LANGS = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6].split(',')
PASSES, AT, MARGIN, SEED = 8, (2, 4, 8), 1.0, 1
AUG = int(os.environ.get('AUG', 0))   # (AUG=K: K pictures of each line, slightly turned and shifted as spike.py does, one a pass in turn)
TAG = f'_aug{AUG}' if AUG else ''
LR, B1, B2, EPS, ACC = 1e-4, 0.9, 0.999, 1e-8, 4
MODULES = ('q', 'k', 'v', 'o', 'gate_up', 'down')
SHAPES = {'q': (1536, 2048), 'k': (1536, 1024), 'v': (1536, 1024), 'o': (2048, 1536), 'gate_up': (1536, 9216), 'down': (4608, 1536)}
RANK, LAYERS, IMG, EOS, N = 16, 16, 59280, 59253, 7471104
os.makedirs(f'{OUT}/results', exist_ok=True)


def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return h.hexdigest()


manifest = {'onnxruntime': ort.__version__, 'aug': AUG, 'passes': PASSES, 'scored_after': AT, 'margin': MARGIN, 'seed': SEED, 'lr': LR, 'accumulate': ACC,
            'lexicon': LANGS, 'unsure': rl.UNSURE, 'files': {f: sha(p) for f, p in [(f, f'{REL}/{f}') for f in ('vision.onnx', 'text.onnx', 'text_lora.onnx', 'embeddings.bin')]
                                                                                      + [(f, f'{TS}/{f}') for f in ('train_step.onnx', 'train_step.onnx.data')]}}
json.dump(manifest, open(f'{OUT}/manifest{TAG}.json', 'w'), indent=1)
print(json.dumps(manifest), flush=True)

truth = json.load(open(f'{DATA}/truth.json'))
folds = json.load(open(FOLDS))
pic = lambda i: f'{DATA}/pictures/{i}.png'


def save(name, got):
    path = f'{OUT}/results/{name}.json'
    old = json.load(open(path)) if os.path.exists(path) else {}
    old.update(got); json.dump(old, open(path, 'w'), ensure_ascii=False, indent=0)


def read_all(ids, name, log):
    t0 = time.time()
    plain = {i: rl.read(pic(i), -1e9, [])[0] for i in ids}
    save(name, plain)
    rep = {i: rl.read(pic(i), MARGIN, log)[0] for i in ids}
    save(f'{name}_repick1', rep)
    print(f'  {name}: {len(ids)} lines read twice in {time.time() - t0:.0f} s; re-pick changed {len(log)} words', flush=True)


# 1. the released reader, no adapter
allids = sorted({i for f in folds for i in f})
if not os.path.exists(f'{OUT}/results/app_base_repick1.json'):
    rl.setup(REL, OUT, LANGS, 'text.onnx')
    read_all(allids, 'app_base', [])

# 2. the adapter, fold by fold
rl.setup(REL, OUT, LANGS, 'text_lora.onnx')
opt = ort.SessionOptions(); opt.intra_op_num_threads = os.cpu_count()
step = ort.InferenceSession(f'{TS}/train_step.onnx', opt, providers=['CPUExecutionProvider'])


def example(i, variant=0):
    from PIL import Image
    img = Image.open(pic(i)).convert('RGB')
    if variant:
        r = random.Random(f'{SEED}/{i}/{variant}')
        img = img.rotate(r.uniform(-1.5, 1.5), resample=Image.BICUBIC, fillcolor=(255, 255, 255), translate=(r.randint(-3, 3), r.randint(-2, 2)))
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': img}, {'type': 'text', 'text': 'Text Recognition:'}]}]
    inp = rl.proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    pid = inp['input_ids'][0].numpy(); g = inp['image_grid_thw'][0].numpy()
    feats = rl.vision.run(None, {'pixel_values': inp['pixel_values'].numpy(), 'pos_ids': rl.vision_pos_ids(int(g[1]), int(g[2]))})[0]
    emb = np.stack([rl.row(t) for t in pid]).astype(np.float32); emb[pid == IMG] = feats
    p = text_position_ids((pid == IMG).astype(int), int(g[1]), int(g[2]))
    target = rl.tok(truth[i], add_special_tokens=False)['input_ids'][:255]
    P, n = emb.shape[0], len(target); nxt = int(p.max()) + 1
    e2 = np.concatenate([emb, np.stack([rl.row(t) for t in target])]) if n else emb
    p2 = np.concatenate([p, np.arange(nxt, nxt + n)[None, :].repeat(3, 0)], 1)
    return {'inputs_embeds': e2[None].astype(np.float32), 'position_ids': p2[:, None, :].astype(np.int64), 'attention_mask': np.ones((1, P + n), np.int64),
            'label_pos': np.arange(P - 1, P + n, dtype=np.int64), 'label_ids': np.array(target + [EOS], np.int64), 'label_weight': np.ones(n + 1, np.float32)}


def as_inputs(lora):
    d, at = {}, 0
    for l in range(LAYERS):
        for mod in MODULES:
            i_, o_ = SHAPES[mod]
            d[f'lora.{l}.{mod}.a'] = lora[at:at + i_ * RANK].reshape(i_, RANK); at += i_ * RANK
            d[f'lora.{l}.{mod}.b'] = lora[at:at + RANK * o_].reshape(RANK, o_); at += RANK * o_
    return d


rl.EXTRA = as_inputs(np.zeros(N, np.float32))
check = {i: rl.read(pic(i), -1e9, [])[0] for i in allids[:8]}
base = json.load(open(f'{OUT}/results/app_base.json'))
print('zero adapter reads as the released file:', sum(check[i] == base[i] for i in check), 'of', len(check), flush=True)

for f, held in enumerate(folds):
    train = sorted(i for i in allids if i not in held)
    t0 = time.time(); ex = [{i: example(i, k) for i in train} for k in range(max(1, AUG))]
    print(f'fold {f}: {len(train)} training lines prepared in {time.time() - t0:.0f} s, {len(held)} held out', flush=True)
    rng = np.random.default_rng(SEED + f)
    lora = np.zeros(N, np.float32); at = 0
    for l in range(LAYERS):
        for mod in MODULES:
            i_, o_ = SHAPES[mod]
            lora[at:at + i_ * RANK] = rng.uniform(-1, 1, i_ * RANK) / math.sqrt(i_); at += i_ * RANK + RANK * o_
    m = np.zeros(N, np.float32); v = np.zeros(N, np.float32); t = 0
    for ep in range(1, PASSES + 1):
        order = train[:]; random.Random(SEED * 100 + 10 * f + ep).shuffle(order)
        acc = np.zeros(N, np.float32); k = 0; total = 0.0; t0 = time.time()
        for j, i in enumerate(order):
            loss, grad = step.run(['loss', 'grad'], {**ex[(ep - 1) % len(ex)][i], 'lora': lora})
            acc += grad; k += 1; total += float(loss)
            if k == ACC or j == len(order) - 1:
                g = acc / k; t += 1
                m = B1 * m + (1 - B1) * g; v = B2 * v + (1 - B2) * g * g
                lora -= LR * (m / (1 - B1 ** t)) / (np.sqrt(v / (1 - B2 ** t)) + EPS)
                acc[:] = 0; k = 0
        print(f'fold {f} pass {ep}: loss {total / len(order):.3f}, {(time.time() - t0) / len(order):.2f} s a line', flush=True)
        if ep in AT:
            rl.EXTRA = as_inputs(lora)
            read_all(held, f'app_lora{TAG}_p{ep}', [])
    rl.EXTRA = as_inputs(np.zeros(N, np.float32))
print('bench app route done', flush=True)
