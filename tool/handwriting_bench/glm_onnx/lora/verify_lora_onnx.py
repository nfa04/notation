"""Checks text_lora.onnx (add_lora_input.py) the way the app runs it: CPU onnxruntime, release files (vision.onnx, embeddings.bin).
  python verify_lora_onnx.py REL DATA LORA_NPY OUT
REL holds vision.onnx, text.onnx, text_lora.onnx, embeddings.bin; DATA truth.json + pictures/; LORA_NPY the trained adapter (flat).
Reads every line three times: the released text.onnx, text_lora.onnx with zeros (must give the same tokens), text_lora.onnx with the
adapter. Writes OUT/onnx_lora.json and prints agreement, CER and time per token."""
import json, os, sys, time
import numpy as np, onnxruntime as ort
from PIL import Image
from rapidfuzz.distance import Levenshtein
from transformers import AutoProcessor
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from glm_parts import vision_pos_ids, text_position_ids

REL, DATA, LORA, OUT = sys.argv[1:5]
os.makedirs(OUT, exist_ok=True)
MODULES = ('q', 'k', 'v', 'o', 'gate_up', 'down')
SHAPES = {'q': (1536, 2048), 'k': (1536, 1024), 'v': (1536, 1024), 'o': (2048, 1536), 'gate_up': (1536, 9216), 'down': (4608, 1536)}
RANK = 16
IMG, EOS, LAYERS = 59280, {59246, 59253}, 16
names = [f'past_key_values.{i}.{kv}' for i in range(LAYERS) for kv in ('key', 'value')]
print('onnxruntime', ort.__version__, flush=True)

proc = AutoProcessor.from_pretrained('zai-org/GLM-OCR')
opt = ort.SessionOptions(); opt.intra_op_num_threads = os.cpu_count()
vision = ort.InferenceSession(f'{REL}/vision.onnx', opt, providers=['CPUExecutionProvider'])
raw = np.fromfile(f'{REL}/embeddings.bin', dtype=np.uint8); nrows = 59392
q8 = raw[:nrows * 1536].view(np.int8).reshape(nrows, 1536); sc = raw[nrows * 1536:].view('<f4')
row = lambda i: q8[i].astype(np.float32) * sc[i]


def split(flat):
    out, at = {}, 0
    for l in range(LAYERS):
        for mod in MODULES:
            k, n = SHAPES[mod]
            out[f'lora.{l}.{mod}.a'] = flat[at:at + k * RANK].reshape(k, RANK); at += k * RANK
            out[f'lora.{l}.{mod}.b'] = flat[at:at + RANK * n].reshape(RANK, n); at += RANK * n
    assert at == flat.size, (at, flat.size)
    return out


feats_cache = {}


def read(text, extra, png, max_tokens=120):
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': Image.open(png).convert('RGB')}, {'type': 'text', 'text': 'Text Recognition:'}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    ids = inp['input_ids'][0].numpy(); g = inp['image_grid_thw'][0].numpy()
    if png not in feats_cache:
        feats_cache[png] = vision.run(None, {'pixel_values': inp['pixel_values'].numpy(), 'pos_ids': vision_pos_ids(int(g[1]), int(g[2]))})[0]
    emb = np.stack([row(i) for i in ids]).astype(np.float32)
    emb[ids == IMG] = feats_cache[png]
    pos = text_position_ids((ids == IMG).astype(int), int(g[1]), int(g[2]))
    past = {n: np.zeros((1, 8, 1, 128), np.float32) for n in names}
    mask = np.zeros((1, 1), np.int64)
    spent = [0.0, 0]

    def step(e, p):
        nonlocal past, mask
        mask = np.concatenate([mask, np.ones((1, e.shape[1]), np.int64)], 1)
        t = time.perf_counter()
        o = text.run(None, {'inputs_embeds': e, 'position_ids': p[:, None, :], 'attention_mask': mask[:, :-e.shape[1]], **past, **extra})
        if e.shape[1] == 1: spent[0] += time.perf_counter() - t; spent[1] += 1
        past = {n: o[1 + k] for k, n in enumerate(names)}
        return o[0]

    logits = step(emb[None], pos)
    nxt = int(pos.max()) + 1; res = []
    for _ in range(max_tokens):
        best = int(logits[0, -1].argmax())
        if best in EOS: break
        res.append(best)
        logits = step(row(best)[None, None], np.full((3, 1), nxt, np.int64)); nxt += 1
    return res, spent


truth = json.load(open(f'{DATA}/truth.json')); ids = sorted(truth)
plain = ort.InferenceSession(f'{REL}/text.onnx', opt, providers=['CPUExecutionProvider'])
lora = ort.InferenceSession(f'{REL}/text_lora.onnx', opt, providers=['CPUExecutionProvider'])
zeros = {k: np.zeros_like(v) for k, v in split(np.zeros(7471104, np.float32)).items()}
adapter = split(np.load(LORA).astype(np.float32))
runs = {'plain': (plain, {}), 'zeros': (lora, zeros), 'adapted': (lora, adapter)}
got = {k: {} for k in runs}; tokens = {k: {} for k in runs}; ms = {}
for name, (sess, extra) in runs.items():
    tt, nn = 0.0, 0
    for i in ids:
        res, spent = read(sess, extra, f'{DATA}/pictures/{i}.png')
        tokens[name][i] = res; got[name][i] = proc.tokenizer.decode(res).strip(); tt += spent[0]; nn += spent[1]
    ms[name] = 1000 * tt / max(nn, 1)
    print(name, f'{ms[name]:.1f} ms/token', flush=True)

same = sum(tokens['plain'][i] == tokens['zeros'][i] for i in ids)
print(f'zeros vs plain: {same}/{len(ids)} lines token for token', flush=True)


def cer(d):
    e = sum(Levenshtein.distance(truth[i], d[i]) for i in ids); return 100 * e / sum(len(truth[i]) for i in ids)


for k in runs: print(f'{k}: CER {cer(got[k]):.1f} % vs truth (adapted: lines it was trained on)')
ref = json.load(open(sys.argv[5])) if len(sys.argv) > 5 else None
if ref:
    print(f'adapted ONNX vs adapted PyTorch: {sum(ref[i] == got["adapted"][i] for i in ids)}/{len(ids)} lines the same, PyTorch CER {cer(ref):.1f} %')
json.dump({'got': got, 'ms_per_token': ms}, open(f'{OUT}/onnx_lora.json', 'w'), ensure_ascii=False, indent=0)
