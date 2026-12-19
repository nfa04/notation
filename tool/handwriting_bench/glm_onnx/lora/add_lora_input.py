"""Gives the released text.onnx (4-bit MatMulNBits) a personal adapter as inputs, without touching its weights:
  python add_lora_input.py text.onnx text_lora.onnx [RANK]
Every projection of the language model (q, k, v, o, gate_up, down of the 16 layers) y = x·W becomes y = x·W + (x·A)·B, with A and B the
inputs `lora.L.M.a` [in, RANK] and `lora.L.M.b` [RANK, out] (L the layer, M the module; the scale alpha / rank is in B already). With A
and B zeros it reads as before, token for token. One input per matrix rather than one long vector: slicing a vector would copy all of
it (30 MB) at every token; inputs the app made once are passed again for nothing.
The flat order of an adapter file (lora.npy, the app's adapter.bin) is the same: layer by layer, the modules in MODULES order, A then B."""
import sys
import onnx
from onnx import helper, TensorProto

src, dst = sys.argv[1], sys.argv[2]
RANK = int(sys.argv[3]) if len(sys.argv) > 3 else 16
MODULES = ('q', 'k', 'v', 'o', 'gate_up', 'down')
# (K, N) of each projection: in and out
SHAPES = {'q': (1536, 2048), 'k': (1536, 1024), 'v': (1536, 1024), 'o': (2048, 1536), 'gate_up': (1536, 9216), 'down': (4608, 1536)}

m = onnx.load(src)
g = m.graph


def attrs(n):
    return {a.name: helper.get_attribute_value(a) for a in n.attribute}


# the projections, found by the name of their weight (the exporter keeps the module path in it)
found = {}
for n in g.node:
    if n.op_type != 'MatMulNBits':
        continue
    w = n.input[1]
    for mod in MODULES:
        key = f'.{mod}_proj.'
        if key in w and '.layers.' in w:
            layer = int(w.split('.layers.')[1].split('.')[0])
            a = attrs(n)
            assert (a['K'], a['N']) == SHAPES[mod], (w, a['K'], a['N'])
            assert (layer, mod) not in found, w
            found[(layer, mod)] = n
layers = sorted({l for l, _ in found})
assert layers == list(range(16)) and len(found) == 16 * len(MODULES), (layers, len(found))

new_nodes = []
for n in g.node:
    hit = next(((l, mod) for (l, mod), x in found.items() if x is n), None)
    if hit is None:
        new_nodes.append(n)
        continue
    l, mod = hit
    k, out = SHAPES[mod]
    a, b = f'lora.{l}.{mod}.a', f'lora.{l}.{mod}.b'
    g.input.append(helper.make_tensor_value_info(a, TensorProto.FLOAT, [k, RANK]))
    g.input.append(helper.make_tensor_value_info(b, TensorProto.FLOAT, [RANK, out]))
    y = n.output[0]
    base = y + '_base'
    n.output[0] = base
    new_nodes.append(n)
    new_nodes.append(helper.make_node('MatMul', [n.input[0], a], [y + '_xa'], name=f'lora_{l}_{mod}_a'))
    new_nodes.append(helper.make_node('MatMul', [y + '_xa', b], [y + '_xab'], name=f'lora_{l}_{mod}_b'))
    new_nodes.append(helper.make_node('Add', [base, y + '_xab'], [y], name=f'lora_{l}_{mod}_add'))
del g.node[:]
g.node.extend(new_nodes)
onnx.checker.check_model(m, full_check=False)
onnx.save_model(m, dst)
print('lora inputs', 2 * len(found), '->', dst)
