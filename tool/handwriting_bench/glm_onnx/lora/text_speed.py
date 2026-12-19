"""Time a decode step of text.onnx against text_lora.onnx (zeros), on an idle machine:  python text_speed.py REL [THREADS]
100 steps each at a cache of 200 positions (a line's prompt and some text), alternating so that neither gets the warmer machine."""
import os, sys, time
import numpy as np, onnxruntime as ort
REL = sys.argv[1]; threads = int(sys.argv[2]) if len(sys.argv) > 2 else os.cpu_count()
MODULES = ('q', 'k', 'v', 'o', 'gate_up', 'down')
SHAPES = {'q': (1536, 2048), 'k': (1536, 1024), 'v': (1536, 1024), 'o': (2048, 1536), 'gate_up': (1536, 9216), 'down': (4608, 1536)}
opt = ort.SessionOptions(); opt.intra_op_num_threads = threads
plain = ort.InferenceSession(f'{REL}/text.onnx', opt, providers=['CPUExecutionProvider'])
lora = ort.InferenceSession(f'{REL}/text_lora.onnx', opt, providers=['CPUExecutionProvider'])
zeros = {f'lora.{l}.{m}.{ab}': np.zeros((SHAPES[m][0], 16) if ab == 'a' else (16, SHAPES[m][1]), np.float32) for l in range(16) for m in MODULES for ab in 'ab'}
P = 200; rng = np.random.default_rng(0)
past = {f'past_key_values.{i}.{kv}': (rng.standard_normal((1, 8, P, 128)) * 0.1).astype(np.float32) for i in range(16) for kv in ('key', 'value')}
feed = {'inputs_embeds': (rng.standard_normal((1, 1, 1536)) * 0.02).astype(np.float32), 'position_ids': np.full((3, 1, 1), P, np.int64), 'attention_mask': np.ones((1, P), np.int64), **past}
t = {'plain': [], 'lora': []}
for k in range(110):
    for name, s, extra in (('plain', plain, {}), ('lora', lora, zeros)):
        t0 = time.perf_counter(); s.run(['logits'], {**feed, **extra}); dt = time.perf_counter() - t0
        if k >= 10: t[name].append(dt)
for name in t: print(f'{threads} threads {name}: median {1000 * np.median(t[name]):.1f} ms a step', flush=True)
