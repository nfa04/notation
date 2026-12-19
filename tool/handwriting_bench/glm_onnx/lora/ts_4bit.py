"""Makes the train step use 4-bit weights like the reading model, instead of 16-bit ones widened to 32 bits (which took 5–7.5 GB):
  python ts_4bit.py SRC DST          SRC: a folder with train_step.onnx (+ .data), best the checkpointed one (CKPT=1 export_train_step.py)
In the exported graph every base weight W [out, in] (16-bit) is used as  MatMul(x, Transpose(Cast(W)))  in the forward (twice when
checkpointed) and as  MatMul(g, Transpose(Transpose(Cast(W))))  = g·W  in the backward. Each such MatMul gets its weight as a plain
32-bit constant (Wᵀ, or W), and onnxruntime's MatMulNBitsQuantizer (4 bits, blocks of 128, symmetric: the reading model's scheme)
turns them into MatMulNBits. The backward's copy is quantised along the other side, so the gradients are a little rougher than with
exact weights: check_4bit in this script compares loss and gradient with train_step_ref.pt."""
import os, sys, collections
import numpy as np, onnx
from onnx import numpy_helper, helper

SRC, DST = sys.argv[1], sys.argv[2]
os.makedirs(DST, exist_ok=True)
m = onnx.load(f'{SRC}/train_step.onnx')
g = m.graph
inits = {i.name: i for i in g.initializer}
producer = {o: n for n in g.node for o in n.output}
cons = collections.defaultdict(list)
for n in g.node:
    for i in n.input: cons[i].append(n)

big = [i for i in g.initializer if len(i.dims) == 2 and i.dims[0] * i.dims[1] > 1_000_000 and i.data_type == onnx.TensorProto.FLOAT16]
print('16-bit weights', len(big), flush=True)
new_inits, drop, done = [], set(), collections.Counter()
for w in big:
    W = numpy_helper.to_array(w).astype(np.float32)                   # [out, in]
    names = {'t': w.name + '_t32', 'n': w.name + '_n32'}
    used = set()
    for cast in cons[w.name]:
        assert cast.op_type == 'Cast', cast.op_type
        drop.add(cast.name)
        for tr in cons[cast.output[0]]:
            assert tr.op_type == 'Transpose', tr.op_type
            drop.add(tr.name)
            for c in cons[tr.output[0]]:
                if c.op_type == 'MatMul' and c.input[1] == tr.output[0]:          # forward: x · Wᵀ
                    c.input[1] = names['t']; used.add('t'); done['forward'] += 1
                elif c.op_type == 'Transpose':                                   # backward: g · W
                    drop.add(c.name)
                    for c2 in cons[c.output[0]]:
                        assert c2.op_type == 'MatMul' and c2.input[1] == c.output[0], (c2.op_type, list(c2.input))
                        c2.input[1] = names['n']; used.add('n'); done['backward'] += 1
                else:
                    raise SystemExit(f'unexpected use of {w.name}: {c.op_type} {list(c.input)}')
    if 't' in used: new_inits.append(numpy_helper.from_array(np.ascontiguousarray(W.T), names['t']))
    if 'n' in used: new_inits.append(numpy_helper.from_array(W, names['n']))
    drop_init = w.name
    del W
    inits.pop(drop_init)
print('rewired', dict(done), flush=True)
keep_nodes = [n for n in g.node if n.name not in drop]
del g.node[:]; g.node.extend(keep_nodes)
keep_inits = [i for i in g.initializer if i.name in inits]
del g.initializer[:]; g.initializer.extend(keep_inits + new_inits)

from onnxruntime.quantization.matmul_nbits_quantizer import MatMulNBitsQuantizer
q = MatMulNBitsQuantizer(m, block_size=128, is_symmetric=True, bits=4)
q.process()
q.model.save_model_to_file(f'{DST}/train_step.onnx', use_external_data_format=True)
mm = collections.Counter(n.op_type for n in q.model.model.graph.node if n.op_type in ('MatMul', 'MatMulNBits'))
print('saved', dict(mm), [(f, os.path.getsize(f'{DST}/{f}') // 2**20) for f in sorted(os.listdir(DST))], flush=True)
