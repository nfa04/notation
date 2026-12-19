"""Checks train_step.onnx in CPU onnxruntime (the app's runtime) and proves the on-device training path end to end:
  python verify_train_step.py REL TS DATA OUT [PASSES]
REL: vision.onnx, text_lora.onnx, embeddings.bin; TS: train_step.onnx + train_step_ref.pt (export_train_step.py); DATA: truth.json +
pictures/. 1. loss and gradient of the reference example against PyTorch's. 2. trains an adapter from scratch with train_step.onnx and
Adam in numpy (what lib/ink/glm_adapter_trainer.dart does: 4 lines a step, lr 1e-4, A uniform +-1/sqrt(in), B zero), PASSES passes
over the lines, printing the loss, the time a line and the memory; 3. reads the lines with that adapter through text_lora.onnx (lines
it was trained on: this proves the path, it is not a score). Runs on Colab, never on the laptop."""
import json, math, os, random, resource, sys, time
import numpy as np, onnxruntime as ort, torch
from PIL import Image
from rapidfuzz.distance import Levenshtein
from transformers import AutoProcessor
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
from glm_parts import vision_pos_ids, text_position_ids

REL, TS, DATA, OUT = sys.argv[1:5]
PASSES = int(sys.argv[5]) if len(sys.argv) > 5 else 3
os.makedirs(OUT, exist_ok=True)
MODULES = ('q', 'k', 'v', 'o', 'gate_up', 'down')
SHAPES = {'q': (1536, 2048), 'k': (1536, 1024), 'v': (1536, 1024), 'o': (2048, 1536), 'gate_up': (1536, 9216), 'down': (4608, 1536)}
RANK, LAYERS, IMG, EOS, N = 16, 16, 59280, 59253, 7471104
rss = lambda: resource.getrusage(resource.RUSAGE_SELF).ru_maxrss // 1024
print('onnxruntime', ort.__version__, flush=True)
opt = ort.SessionOptions(); opt.intra_op_num_threads = os.cpu_count()
t0 = time.time()
step_sess = ort.InferenceSession(f'{TS}/train_step.onnx', opt, providers=['CPUExecutionProvider'])
print(f'train_step.onnx opened in {time.time() - t0:.0f} s, peak RSS {rss()} MB', flush=True)
print('inputs', [(i.name, i.shape) for i in step_sess.get_inputs()], flush=True)

# 1. against PyTorch
ref = torch.load(f'{TS}/train_step_ref.pt')
lora, e, pos, mask, lp, li, lw = [a.numpy() for a in ref['args']]
t0 = time.time()
loss, grad = step_sess.run(['loss', 'grad'], {'inputs_embeds': e, 'position_ids': pos, 'attention_mask': mask, 'label_pos': lp, 'label_ids': li, 'label_weight': lw.astype(np.float32), 'lora': lora})
want_l, want_g = ref['loss'].item(), ref['grad'].numpy()
rel = np.linalg.norm(grad - want_g) / np.linalg.norm(want_g)
cos = float(grad @ want_g / (np.linalg.norm(grad) * np.linalg.norm(want_g)))
print(f'reference example: loss {float(loss):.5f} vs PyTorch {want_l:.5f}; gradient relative error {rel:.2e}, cosine {cos:.6f} ({time.time() - t0:.1f} s)', flush=True)

# 2. training from scratch on the lines
proc = AutoProcessor.from_pretrained('zai-org/GLM-OCR'); tok = proc.tokenizer
vision = ort.InferenceSession(f'{REL}/vision.onnx', opt, providers=['CPUExecutionProvider'])
raw = np.fromfile(f'{REL}/embeddings.bin', dtype=np.uint8); nrows = 59392
q8 = raw[:nrows * 1536].view(np.int8).reshape(nrows, 1536); sc = raw[nrows * 1536:].view('<f4')
row = lambda i: q8[i].astype(np.float32) * sc[i]
truth = json.load(open(f'{DATA}/truth.json')); ids = sorted(truth)


def prompt(i):
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': Image.open(f'{DATA}/pictures/{i}.png').convert('RGB')}, {'type': 'text', 'text': 'Text Recognition:'}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    pid = inp['input_ids'][0].numpy(); g = inp['image_grid_thw'][0].numpy()
    feats = vision.run(None, {'pixel_values': inp['pixel_values'].numpy(), 'pos_ids': vision_pos_ids(int(g[1]), int(g[2]))})[0]
    emb = np.stack([row(t) for t in pid]).astype(np.float32); emb[pid == IMG] = feats
    return emb, text_position_ids((pid == IMG).astype(int), int(g[1]), int(g[2]))


examples = {}
for i in ids:
    emb, p = prompt(i)
    target = tok(truth[i], add_special_tokens=False)['input_ids'][:255]
    P, n = emb.shape[0], len(target)
    nxt = int(p.max()) + 1
    e2 = np.concatenate([emb, np.stack([row(t) for t in target])]) if n else emb
    p2 = np.concatenate([p, np.arange(nxt, nxt + n)[None, :].repeat(3, 0)], 1)
    examples[i] = {'inputs_embeds': e2[None].astype(np.float32), 'position_ids': p2[:, None, :].astype(np.int64), 'attention_mask': np.ones((1, P + n), np.int64),
                   'label_pos': np.arange(P - 1, P + n, dtype=np.int64), 'label_ids': np.array(target + [EOS], np.int64), 'label_weight': np.ones(n + 1, np.float32)}
print('examples ready; tokens a line', round(np.mean([x['inputs_embeds'].shape[1] for x in examples.values()])), flush=True)

rng = np.random.default_rng(7)
lora = np.zeros(N, np.float32); at = 0
for l in range(LAYERS):
    for mod in MODULES:
        i_, o_ = SHAPES[mod]
        lora[at:at + i_ * RANK] = rng.uniform(-1, 1, i_ * RANK) / math.sqrt(i_); at += i_ * RANK + RANK * o_
m = np.zeros(N, np.float32); v = np.zeros(N, np.float32); t = 0
lr, b1, b2, eps = 1e-4, 0.9, 0.999, 1e-8
times = []
for ep in range(1, PASSES + 1):
    order = ids[:]; random.Random(700 + ep).shuffle(order)
    acc = np.zeros(N, np.float32); k = 0; total = 0.0
    for j, i in enumerate(order):
        s = time.time()
        loss, grad = step_sess.run(['loss', 'grad'], {**examples[i], 'lora': lora})
        times.append(time.time() - s)
        acc += grad; k += 1; total += float(loss)
        if k == 4 or j == len(order) - 1:
            g = acc / k; t += 1
            m = b1 * m + (1 - b1) * g; v = b2 * v + (1 - b2) * g * g
            lora -= lr * (m / (1 - b1 ** t)) / (np.sqrt(v / (1 - b2 ** t)) + eps)
            acc[:] = 0; k = 0
    print(f'pass {ep}: loss {total / len(order):.3f}, {np.mean(times[-len(order):]):.2f} s a line, peak RSS {rss()} MB', flush=True)
np.save(f'{OUT}/lora_ort.npy', lora)

# 3. reading with it
text = ort.InferenceSession(f'{REL}/text_lora.onnx', opt, providers=['CPUExecutionProvider'])
names = [f'past_key_values.{i}.{kv}' for i in range(LAYERS) for kv in ('key', 'value')]
inputs, at = {}, 0
for l in range(LAYERS):
    for mod in MODULES:
        i_, o_ = SHAPES[mod]
        inputs[f'lora.{l}.{mod}.a'] = lora[at:at + i_ * RANK].reshape(i_, RANK); at += i_ * RANK
        inputs[f'lora.{l}.{mod}.b'] = lora[at:at + RANK * o_].reshape(RANK, o_); at += RANK * o_
got = {}
for i in ids:
    emb, p = prompt(i)
    past = {nm: np.zeros((1, 8, 1, 128), np.float32) for nm in names}; mask = np.zeros((1, 1), np.int64)

    def run(e, pp):
        global past, mask
        mask = np.concatenate([mask, np.ones((1, e.shape[1]), np.int64)], 1)
        o = text.run(None, {'inputs_embeds': e, 'position_ids': pp[:, None, :], 'attention_mask': mask[:, :-e.shape[1]], **past, **inputs})
        past = {nm: o[1 + k2] for k2, nm in enumerate(names)}
        return o[0]
    lg = run(emb[None], p); nxt = int(p.max()) + 1; res = []
    for _ in range(120):
        b = int(lg[0, -1].argmax())
        if b in (59246, EOS): break
        res.append(b); lg = run(row(b)[None, None], np.full((3, 1), nxt, np.int64)); nxt += 1
    got[i] = tok.decode(res).strip()
c = 100 * sum(Levenshtein.distance(truth[i], got[i]) for i in ids) / sum(len(truth[i]) for i in ids)
print(f'read with the ONNX-trained adapter: CER {c:.1f} % on the lines it was trained on (released model: 11.2 %)', flush=True)
json.dump(got, open(f'{OUT}/read_ort_trained.json', 'w'), ensure_ascii=False, indent=0)
print('train step check done', flush=True)
