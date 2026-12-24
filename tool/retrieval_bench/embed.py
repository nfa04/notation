# The sentence model for the bench: a line of JSON in ({"t": text, "q": is it a question}), a line of 384 numbers out. Usage: embed.py DIR minilm|english|e5
# e5 wants a prefix, and its cosines all lie between 0.7 and 0.9, where the app's limits mean nothing: its mean over texts that are not in the
# library is taken off, which spreads them out (so the app's limits can stay as they are).
import json, os, sys, urllib.request
import numpy as np, onnxruntime as ort
from tokenizers import Tokenizer
d, name = sys.argv[1:3]
repo = {'minilm': 'Xenova/paraphrase-multilingual-MiniLM-L12-v2', 'english': 'Xenova/all-MiniLM-L6-v2', 'e5': 'Xenova/multilingual-e5-small'}[name]
def get(p, n):
    f = os.path.join(d, name + n)
    if not os.path.exists(f): t = f + str(os.getpid()); urllib.request.urlretrieve(f'https://huggingface.co/{repo}/resolve/main/{p}', t); os.rename(t, f)
    return f
tok = Tokenizer.from_file(get('tokenizer.json', '.json')); tok.no_truncation(); tok.no_padding()
o = ort.SessionOptions(); o.intra_op_num_threads = 2; o.inter_op_num_threads = 1
s = ort.InferenceSession(get('onnx/model_quantized.onnx', '.onnx'), o, providers=['CPUExecutionProvider']); names = {i.name for i in s.get_inputs()}
first, last = (101, 102) if name == 'english' else (0, 2)
unit = lambda v: v / (np.linalg.norm(v) or 1)
def raw(t, q):
    if name == 'e5': t = ('query: ' if q else 'passage: ') + t
    ids = tok.encode(t, add_special_tokens=False).ids; tot = np.zeros(384)
    for i in range(0, min(len(ids), 254 * 4), 254):  # (the windows of UnigramTokenizer)
        a = np.array([[first] + ids[i:i + 254] + [last]], dtype=np.int64); f = {'input_ids': a, 'attention_mask': np.ones_like(a)}
        if 'token_type_ids' in names: f['token_type_ids'] = np.zeros_like(a)
        tot += unit(s.run(None, f)[0][0].mean(0))
    return unit(tot)
mean = {True: 0, False: 0}
if name == 'e5':
    held = json.load(open(os.path.join(d, 'library.json')))['held'][::3]
    mean = {True: np.mean([raw(q, True) for _, q in held], 0), False: np.mean([raw(p, False) for p in dict.fromkeys(p for p, _ in held)], 0)}
print('ready', flush=True)
for line in sys.stdin:
    m = json.loads(line); print(json.dumps([round(float(x), 6) for x in unit(raw(m['t'], m['q']) - mean[m['q']])]), flush=True)
