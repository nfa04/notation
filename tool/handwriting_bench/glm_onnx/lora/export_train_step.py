"""Makes train_step.onnx: one training step of a personal adapter (rank 16 LoRA on q, k, v, o, gate_up, down of GLM-OCR's language
model), forward AND backward, as a plain ONNX graph that the onnxruntime the app already ships can run (onnxruntime's own training
packages were given up after 1.19). Runs on a GPU machine (Colab), never on the laptop.

  python export_train_step.py REL OUT          (REL: the released text.onnx; OUT gets train_step.onnx + .data)

Inputs  inputs_embeds [1,T,1536] float, position_ids [3,1,T] int64, attention_mask [1,T] int64 (1 real, 0 padding at the end),
        label_pos [L] int64, label_ids [L] int64, label_weight [L] float, lora [7471104] float (the flat adapter: layer by layer,
        q k v o gate_up down, A [in,16] then B [16,out], the scale folded into B)
Outputs loss [] float (weighted mean cross-entropy), grad [7471104] float (d loss / d lora)
The frozen weights are the 4-bit weights of the released text.onnx, dequantised (so the adapter learns to correct what the app reads
with), stored as 16-bit floats and widened inside the graph. The graph comes from torch.func.grad_and_value traced by make_fx into core
ATen operations (the decompositions turn the backward kernels into ordinary ones), then exported by the ONNX exporter."""
import os, sys, time
import numpy as np, onnx, torch, torch.nn.functional as F
from onnx import numpy_helper
from transformers import AutoModelForImageTextToText
from transformers.models.glm_ocr import modeling_glm_ocr as M

REL, OUT = sys.argv[1], sys.argv[2]
os.makedirs(OUT, exist_ok=True)
MODULES = ('q', 'k', 'v', 'o', 'gate_up', 'down')
SHAPES = {'q': (1536, 2048), 'k': (1536, 1024), 'v': (1536, 1024), 'o': (2048, 1536), 'gate_up': (1536, 9216), 'down': (4608, 1536)}
RANK, LAYERS, HEADS, KV, HD = 16, 16, 16, 8, 128
CKPT = os.environ.get('CKPT') == '1'   # recompute each layer in the backward (see ckpt_step)
N = LAYERS * sum(RANK * (i + o) for i, o in SHAPES.values())
assert N == 7471104


def dequantised(path):
    """The weights of the MatMulNBits nodes of text.onnx as [out, in] float32, by node number (node_linear_K_Q4)."""
    m = onnx.load(path)
    inits = {i.name: i for i in m.graph.initializer}
    out = {}
    for n in m.graph.node:
        if n.op_type != 'MatMulNBits':
            continue
        a = {x.name: onnx.helper.get_attribute_value(x) for x in n.attribute}
        K, Nn, bits, block = a['K'], a['N'], a['bits'], a['block_size']
        assert bits == 4
        q = numpy_helper.to_array(inits[n.input[1]])                    # [N, blocks, block/2] uint8
        scales = numpy_helper.to_array(inits[n.input[2]]).reshape(Nn, -1).astype(np.float32)
        if len(n.input) > 3 and n.input[3]:
            zp = numpy_helper.to_array(inits[n.input[3]])
            raise SystemExit(f'zero points not handled ({n.name}, {zp.shape})')
        lo, hi = q & 0x0F, q >> 4
        vals = np.stack([lo, hi], -1).reshape(Nn, -1).astype(np.float32)   # low nibble first
        w = (vals - 8.0) * np.repeat(scales, block, axis=1)
        out[int(n.name.split('_')[2]) if n.name.count('_') == 3 else 0] = w[:, :K]
    return out


model = AutoModelForImageTextToText.from_pretrained('zai-org/GLM-OCR', dtype=torch.float32).eval()
lm, head = model.model.language_model, model.lm_head
model.model.visual = None
W = dequantised(f'{REL}/text.onnx')
assert len(W) == 97, len(W)
# a check that the numbering is right: the dequantised weight is close to the original one
for k, mod in ((0, lm.layers[0].self_attn.q_proj), (5, lm.layers[0].mlp.down_proj), (96, head)):
    ref = mod.weight.detach().numpy(); err = np.abs(W[k] - ref).mean() / np.abs(ref).mean()
    print(f'node {k}: mean relative error of the 4-bit weight {err:.3f}', flush=True)
    assert err < 0.2, err


def weight(k):   # (16-bit in the file, widened in the graph)
    return torch.from_numpy(W[k]).to(torch.float16)


Ws = [[weight(6 * l + j) for j in range(6)] for l in range(LAYERS)]
Whead = weight(96)
norms = [(l.input_layernorm, l.post_self_attn_layernorm, l.post_attention_layernorm, l.post_mlp_layernorm) for l in lm.layers]
for p in model.parameters():
    p.requires_grad_(False)


def pieces(lora):
    out, at = [], 0
    for l in range(LAYERS):
        row = []
        for mod in MODULES:
            i, o = SHAPES[mod]
            a = lora[at:at + i * RANK].view(i, RANK); at += i * RANK
            b = lora[at:at + RANK * o].view(RANK, o); at += RANK * o
            row.append((a, b))
        out.append(row)
    return out


def proj(x, w, ab):
    return F.linear(x, w.float()) + (x @ ab[0]) @ ab[1]


def loss_of(lora, inputs_embeds, position_ids, attention_mask, label_pos, label_ids, label_weight):
    t = inputs_embeds.shape[1]
    cos, sin = lm.rotary_emb(inputs_embeds, position_ids)
    causal = torch.arange(t)[None, :] <= torch.arange(t)[:, None]
    allowed = causal[None] & (attention_mask[:, None, :] != 0)                # [1, t, t]
    bias = torch.where(allowed, 0.0, -1e9)[:, None]                            # [1, 1, t, t]
    h = inputs_embeds
    P = pieces(lora)

    def layer(h, l, *ab):
        n_in, n_attn, n_mlp_in, n_mlp_out = norms[l]
        wq, wk, wv, wo, wgu, wd = Ws[l]
        pq, pk, pv, po, pgu, pd = [(ab[2 * j], ab[2 * j + 1]) for j in range(6)]
        x = n_in(h)
        q = proj(x, wq, pq).view(1, t, HEADS, HD).transpose(1, 2)
        k = proj(x, wk, pk).view(1, t, KV, HD).transpose(1, 2)
        v = proj(x, wv, pv).view(1, t, KV, HD).transpose(1, 2)
        q, k = M.apply_rotary_pos_emb(q, k, cos, sin)
        k, v = M.repeat_kv(k, HEADS // KV), M.repeat_kv(v, HEADS // KV)
        att = torch.softmax(q @ k.transpose(-1, -2) * HD ** -0.5 + bias, dim=-1)   # (written out: the fused attention has no plain backward)
        o = proj((att @ v).transpose(1, 2).reshape(1, t, HEADS * HD), wo, po)
        h = h + n_attn(o)
        up = proj(n_mlp_in(h), wgu, pgu)
        gate, up = up.chunk(2, dim=-1)
        return h + n_mlp_out(proj(up * F.silu(gate), wd, pd))

    for l in range(LAYERS):
        ab = [m for pair in P[l] for m in pair]
        h = layer(h, l, *ab)
    hs = lm.norm(h[0, label_pos])                                               # [L, 1536]
    logits = F.linear(hs, Whead.float())
    ce = F.cross_entropy(logits, label_ids, reduction='none')
    return (ce * label_weight).sum() / label_weight.sum().clamp_min(1.0)


def example(T=40, L=12, seed=0):
    g = torch.Generator().manual_seed(seed)
    e = torch.randn(1, T, 1536, generator=g) * 0.02
    pos = torch.arange(T)[None, None, :].expand(3, 1, T).contiguous()
    mask = torch.ones(1, T, dtype=torch.int64); mask[0, -3:] = 0
    lp = torch.arange(T - 3 - L, T - 3); li = torch.randint(0, 59000, (L,), generator=g); lw = torch.ones(L); lw[-2:] = 0
    lora = torch.randn(N, generator=g) * 1e-3
    return lora, e, pos, mask, lp, li, lw


def plain_step(lora, *data):
    grad, loss = torch.func.grad_and_value(loss_of)(lora, *data)
    return loss, grad


def ckpt_step(lora, inputs_embeds, position_ids, attention_mask, label_pos, label_ids, label_weight):
    """plain_step with the checkpointing written out (torch.func cannot trace torch.utils.checkpoint: it needs saved-tensor hooks): a
    forward that keeps only what goes into each layer, then from the last layer back, each layer worked out again with torch.func.vjp
    and the gradient taken through it. A layer's insides (and its weights widened to 32 bits) live only while it is worked on: memory
    for one layer at a time, for about one more forward of time. The same numbers as plain_step."""
    t = inputs_embeds.shape[1]
    cos, sin = lm.rotary_emb(inputs_embeds, position_ids)
    causal = torch.arange(t)[None, :] <= torch.arange(t)[:, None]
    allowed = causal[None] & (attention_mask[:, None, :] != 0)
    bias = torch.where(allowed, 0.0, -1e9)[:, None]
    P = pieces(lora)
    abs_ = [[m for pair in P[l] for m in pair] for l in range(LAYERS)]

    def layer(h, l, *ab):
        n_in, n_attn, n_mlp_in, n_mlp_out = norms[l]
        wq, wk, wv, wo, wgu, wd = Ws[l]
        pq, pk, pv, po, pgu, pd = [(ab[2 * j], ab[2 * j + 1]) for j in range(6)]
        x = n_in(h)
        q = proj(x, wq, pq).view(1, t, HEADS, HD).transpose(1, 2)
        k = proj(x, wk, pk).view(1, t, KV, HD).transpose(1, 2)
        v = proj(x, wv, pv).view(1, t, KV, HD).transpose(1, 2)
        q, k = M.apply_rotary_pos_emb(q, k, cos, sin)
        k, v = M.repeat_kv(k, HEADS // KV), M.repeat_kv(v, HEADS // KV)
        att = torch.softmax(q @ k.transpose(-1, -2) * HD ** -0.5 + bias, dim=-1)
        o = proj((att @ v).transpose(1, 2).reshape(1, t, HEADS * HD), wo, po)
        h = h + n_attn(o)
        up = proj(n_mlp_in(h), wgu, pgu)
        gate, up = up.chunk(2, dim=-1)
        return h + n_mlp_out(proj(up * F.silu(gate), wd, pd))

    def head(h):
        hs = lm.norm(h[0, label_pos])
        ce = F.cross_entropy(F.linear(hs, Whead.float()), label_ids, reduction='none')
        return (ce * label_weight).sum() / label_weight.sum().clamp_min(1.0)

    into = [inputs_embeds]
    for l in range(LAYERS):
        into.append(layer(into[-1], l, *abs_[l]))
    loss, back = torch.func.vjp(head, into[-1])
    (g,) = back(torch.ones_like(loss))
    grads = [None] * LAYERS
    for l in reversed(range(LAYERS)):
        _, back = torch.func.vjp(lambda h, *ab, l=l: layer(h, l, *ab), into[l], *abs_[l])
        out = back(g)
        g = out[0]
        grads[l] = [x.reshape(-1) for x in out[1:]]
    return loss, torch.cat([x for l in range(LAYERS) for x in grads[l]])


step = ckpt_step if CKPT else plain_step


args = example()
with torch.no_grad():
    t0 = time.time(); want_loss, want_grad = step(*args); print(f'eager step {time.time() - t0:.1f} s, loss {want_loss.item():.4f}', flush=True)
    if CKPT:
        pl, pg = plain_step(*args)
        print(f'checkpointed vs plain: loss {want_loss.item():.6f} / {pl.item():.6f}, grad max diff {(want_grad - pg).abs().max().item():.2e}', flush=True)

from torch.fx.experimental.proxy_tensor import make_fx
from torch._decomp import core_aten_decompositions
gm = make_fx(step, decomposition_table=core_aten_decompositions(), tracing_mode='symbolic', _allow_non_fake_inputs=True)(*args)   # (the weights are real constants)
print('traced:', len(gm.graph.nodes), 'nodes', flush=True)
# (the decomposed backward makes buffers with aten.empty_permuted / empty, which the ONNX exporter cannot translate: every value of
# them is written before it is read, so zeros of the same shape are the same graph)
aten = torch.ops.aten
for node in gm.graph.nodes:
    if node.op == 'call_function' and node.target in (aten.empty_permuted.default, aten.empty.memory_format, aten.empty_strided.default):
        kw = {k: v for k, v in node.kwargs.items() if k in ('dtype', 'device')}
        node.target, node.args, node.kwargs = aten.zeros.default, (node.args[0],), kw
gm.graph.lint(); gm.recompile()
print('ops:', sorted({str(n.target) for n in gm.graph.nodes if n.op == 'call_function'}), flush=True)
args_check = example(T=33, L=7, seed=1)
with torch.no_grad():
    a_l, a_g = gm(*args_check); b_l, b_g = step(*args_check)
print(f'traced graph vs eager on another shape: loss {a_l.item():.5f} / {b_l.item():.5f}, grad max diff {(a_g - b_g).abs().max().item():.2e}', flush=True)


class Step(torch.nn.Module):
    def __init__(self, gm):
        super().__init__(); self.gm = gm

    def forward(self, inputs_embeds, position_ids, attention_mask, label_pos, label_ids, label_weight, lora):
        return self.gm(lora, inputs_embeds, position_ids, attention_mask, label_pos, label_ids, label_weight)


lora, e, pos, mask, lp, li, lw = args
from torch.export import Dim
T, L = Dim('T', min=4, max=1024), Dim('L', min=2, max=256)
shapes = {'inputs_embeds': {1: T}, 'position_ids': {2: T}, 'attention_mask': {1: T}, 'label_pos': {0: L}, 'label_ids': {0: L}, 'label_weight': {0: L}, 'lora': None}
prog = torch.onnx.export(Step(gm), (e, pos, mask, lp, li, lw, lora), dynamic_shapes=shapes,
                         input_names=['inputs_embeds', 'position_ids', 'attention_mask', 'label_pos', 'label_ids', 'label_weight', 'lora'],
                         output_names=['loss', 'grad'], opset_version=18, dynamo=True, optimize=not CKPT)   # (CKPT: no common-subexpression merging of the recomputation)
prog.save(f'{OUT}/train_step.onnx', external_data=True)
torch.save({'args': args, 'loss': want_loss, 'grad': want_grad}, f'{OUT}/train_step_ref.pt')
print('exported', [(f, os.path.getsize(f'{OUT}/{f}') // 2**20) for f in sorted(os.listdir(OUT)) if f.startswith('train_step')], flush=True)
