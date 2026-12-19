"""Memory and time of train_step.onnx in a process of its own (no PyTorch loaded), per onnxruntime setting:
  python ts_memory.py TS LEVEL ARENA     LEVEL: disable|basic|extended|all; ARENA: 0|1
Prints the peak RSS after opening and after three steps of a line of 161 tokens (the average of the user's lines), and the time a step."""
import os, resource, sys, time
import numpy as np, onnxruntime as ort

TS, LEVEL, ARENA = sys.argv[1], sys.argv[2], sys.argv[3] == '1'
rss = lambda: resource.getrusage(resource.RUSAGE_SELF).ru_maxrss // 1024
opt = ort.SessionOptions(); opt.intra_op_num_threads = os.cpu_count()
nofold = LEVEL in ('nofold', 'nofoldonly'); only = LEVEL == 'nofoldonly'; LEVEL = 'all' if nofold else LEVEL
opt.graph_optimization_level = {'disable': ort.GraphOptimizationLevel.ORT_DISABLE_ALL, 'basic': ort.GraphOptimizationLevel.ORT_ENABLE_BASIC,
                                 'extended': ort.GraphOptimizationLevel.ORT_ENABLE_EXTENDED, 'all': ort.GraphOptimizationLevel.ORT_ENABLE_ALL}[LEVEL]
opt.enable_cpu_mem_arena = ARENA
base = rss(); t0 = time.time()
# (nofold: every optimisation but constant folding, which would widen all the 16-bit weights to 32 bits once, when opening, and the
# merging of equal computations, which would merge a checkpointed graph's recomputation with its first forward)
s = ort.InferenceSession(f'{TS}/train_step.onnx', opt, providers=['CPUExecutionProvider'], disabled_optimizers=(['ConstantFolding'] if only else ['ConstantFolding', 'CommonSubexpressionElimination']) if nofold else None)
opened = rss(); topen = time.time() - t0
T, L = 161, 30
rng = np.random.default_rng(0)
feed = {'inputs_embeds': (rng.standard_normal((1, T, 1536)) * 0.02).astype(np.float32), 'position_ids': np.arange(T)[None, None, :].repeat(3, 0).astype(np.int64),
        'attention_mask': np.ones((1, T), np.int64), 'label_pos': np.arange(T - L, T, dtype=np.int64), 'label_ids': rng.integers(0, 59000, L).astype(np.int64),
        'label_weight': np.ones(L, np.float32), 'lora': (rng.standard_normal(7471104) * 1e-3).astype(np.float32)}
times = []
for _ in range(3):
    t0 = time.time(); s.run(['loss', 'grad'], feed); times.append(time.time() - t0)
print(f'{TS} {("nofoldonly" if only else "nofold") if nofold else LEVEL} arena={int(ARENA)}: python {base} MB, after open {opened} MB ({topen:.0f} s), after steps {rss()} MB, step {min(times):.2f} s (first {times[0]:.2f} s)', flush=True)
