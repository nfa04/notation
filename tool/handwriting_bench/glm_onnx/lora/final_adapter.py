"""Trains the chosen setting (all_r16: q, k, v, o, gate_up, down of the language model, rank 16, alpha 32) on ALL lines in DATA for
8 passes and writes, into OUT:
  adapter/            the peft adapter
  lora.npy            the adapter as the app feeds it to text.onnx (input `lora`, float32): for layer 0..15, for q, k, v, o, gate_up,
                      down: A [in, 16] then B [16, out], row-major, with the scale alpha / rank folded into B
  read_adapted.json   what PyTorch (bf16) reads with the adapter (the lines it was trained on: for comparing with ONNX, not a score)
  tok_golden.json     token ids the HF tokenizer gives some texts (for the app's encoder tests)
Runs on a GPU machine (Colab), never on the laptop.   python final_adapter.py DATA OUT"""
import json, os, random, sys, time

import numpy as np
import torch
from PIL import Image
from transformers import AutoModelForImageTextToText, AutoProcessor
from peft import LoraConfig, get_peft_model

DATA, OUT = sys.argv[1], sys.argv[2]
os.makedirs(OUT, exist_ok=True)
MODEL, PROMPT, SEED, EPOCHS, ACCUMULATE = 'zai-org/GLM-OCR', 'Text Recognition:', 7, 8, 4
RANK, ALPHA, LR = 16, 32, 1e-4
MODULES = ('q_proj', 'k_proj', 'v_proj', 'o_proj', 'gate_up_proj', 'down_proj')
EOS = 59253   # <|user|>: how GLM-OCR ends a reading

truth = json.load(open(f'{DATA}/truth.json'))
ids = sorted(truth)
proc = AutoProcessor.from_pretrained(MODEL)

# the tokenizer goldens (texts like the person's, umlauts, LaTeX, spaces, digits, marks)
samples = ['Subtraktion', 'Das Trägheitsmoment bzgl. der z-Achse lässt', ' Größe: 2024, 12345 und x-Achse!', 'A = L · U', "it's we'll",
           'if 0 -> Do nothing', '$ \\frac{a}{b} $  two  spaces', 'line\nbreak', 'Vorwärtssubstitution', 'ÄÖÜäöüß €', '(z-Richtung)', '1)a) Wir']
samples += [truth[i] for i in ids]
json.dump([{'text': s, 'ids': proc.tokenizer(s, add_special_tokens=False)['input_ids']} for s in samples],
          open(f'{OUT}/tok_golden.json', 'w'), ensure_ascii=False)

base = AutoModelForImageTextToText.from_pretrained(MODEL, dtype=torch.bfloat16).cuda().eval()


def inputs(img):
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': img}, {'type': 'text', 'text': PROMPT}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    inp.pop('token_type_ids', None)
    return inp


def picture(i, augment=False):
    img = Image.open(f'{DATA}/pictures/{i}.png').convert('RGB')
    if augment:
        img = img.rotate(random.uniform(-1.5, 1.5), resample=Image.BICUBIC, fillcolor=(255, 255, 255), translate=(random.randint(-3, 3), random.randint(-2, 2)))
    return img


def example(i):
    inp = inputs(picture(i, augment=True))
    target = proc.tokenizer(truth[i], add_special_tokens=False)['input_ids'] + [EOS]
    n = inp['input_ids'].shape[1]
    t = torch.tensor([target])
    batch = dict(inp)
    batch['input_ids'] = torch.cat([inp['input_ids'], t], 1)
    batch['attention_mask'] = torch.cat([inp['attention_mask'], torch.ones_like(t)], 1)
    for k, v in inp.items():
        if k not in ('input_ids', 'attention_mask') and torch.is_tensor(v) and v.dim() == 2 and v.shape[1] == n:
            batch[k] = torch.cat([v, torch.zeros_like(t)], 1)
    labels = torch.full_like(batch['input_ids'], -100)
    labels[0, n:] = t[0]
    batch['labels'] = labels
    return {k: (v.to('cuda') if torch.is_tensor(v) else v) for k, v in batch.items()}


random.seed(SEED); torch.manual_seed(SEED)
pattern = r'.*language_model.*\.(' + '|'.join(MODULES) + r')$'
model = get_peft_model(base, LoraConfig(r=RANK, lora_alpha=ALPHA, lora_dropout=0.05, target_modules=pattern, bias='none'))
model.print_trainable_parameters()
opt = torch.optim.AdamW([p for p in model.parameters() if p.requires_grad], lr=LR, weight_decay=0.0)
for epoch in range(1, EPOCHS + 1):
    model.train()
    order = ids[:]
    random.Random(SEED * 100 + epoch).shuffle(order)
    total = 0.0
    for k, i in enumerate(order):
        loss = model(**example(i)).loss
        (loss / ACCUMULATE).backward()
        total += loss.item()
        if (k + 1) % ACCUMULATE == 0 or k == len(order) - 1:
            opt.step(); opt.zero_grad()
    print(f'epoch {epoch}: loss {total / len(order):.3f}', flush=True)
model.save_pretrained(f'{OUT}/adapter')

# the flat vector in the app's layout
flat = []
lm = model.base_model.model.model.language_model
for layer in lm.layers:
    for name in MODULES:
        mod = getattr(layer.self_attn, name) if hasattr(layer.self_attn, name) else getattr(layer.mlp, name)
        a = mod.lora_A['default'].weight.float().detach().cpu().numpy()          # [r, in]
        b = mod.lora_B['default'].weight.float().detach().cpu().numpy()          # [out, r]
        flat += [a.T.reshape(-1), (b.T * (ALPHA / RANK)).reshape(-1)]
flat = np.concatenate(flat).astype(np.float32)
np.save(f'{OUT}/lora.npy', flat)
print('lora values', flat.size, flush=True)

model.eval(); got = {}
with torch.no_grad():
    for i in ids:
        inp = inputs(picture(i)).to('cuda')
        gen = model.generate(**inp, max_new_tokens=120, do_sample=False)
        got[i] = proc.decode(gen[0][inp['input_ids'].shape[1]:], skip_special_tokens=True).strip()
json.dump(got, open(f'{OUT}/read_adapted.json', 'w'), ensure_ascii=False, indent=0)
print('final adapter done', flush=True)
