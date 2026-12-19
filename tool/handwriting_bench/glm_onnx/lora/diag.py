"""Why does training start at loss 4.8 when the model reads most lines right? Compares, for lines the model reads exactly, the tokens it
generates with the tokens spike.py trains on, and the loss of the plain model on (a) its own generated tokens, (b) spike.py's targets,
with and without the slight turn of spike.py's augmentation.

  python diag.py DATA
"""
import json, random, sys

import torch
from PIL import Image
from transformers import AutoModelForImageTextToText, AutoProcessor

DATA = sys.argv[1]
MODEL, PROMPT = 'zai-org/GLM-OCR', 'Text Recognition:'
truth = json.load(open(f'{DATA}/truth.json'))
proc = AutoProcessor.from_pretrained(MODEL)
model = AutoModelForImageTextToText.from_pretrained(MODEL, dtype=torch.bfloat16).cuda().eval()
eos = model.generation_config.eos_token_id
eos = eos[0] if isinstance(eos, (list, tuple)) else eos


def inputs(img):
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': img}, {'type': 'text', 'text': PROMPT}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    inp.pop('token_type_ids', None)
    return inp


@torch.no_grad()
def loss_of(inp, target):
    n = inp['input_ids'].shape[1]
    t = torch.tensor([target])
    batch = dict(inp)
    batch['input_ids'] = torch.cat([inp['input_ids'], t], 1)
    batch['attention_mask'] = torch.cat([inp['attention_mask'], torch.ones_like(t)], 1)
    extra = []
    for k, v in inp.items():
        if k not in ('input_ids', 'attention_mask') and torch.is_tensor(v) and v.dim() == 2 and v.shape[1] == n:
            batch[k] = torch.cat([v, torch.zeros_like(t)], 1)
            extra.append(k)
    labels = torch.full_like(batch['input_ids'], -100)
    labels[0, n:] = t[0]
    batch['labels'] = labels
    batch = {k: (v.cuda() if torch.is_tensor(v) else v) for k, v in batch.items()}
    return model(**batch).loss.item(), extra


print('inputs keys:', list(inputs(Image.new('RGB', (200, 140), 'white')).keys()))
shown = 0
for i in sorted(truth):
    img = Image.open(f'{DATA}/pictures/{i}.png').convert('RGB')
    inp = inputs(img)
    with torch.no_grad():
        gen = model.generate(**inp.to('cuda'), max_new_tokens=120, do_sample=False)
    own = gen[0][inp['input_ids'].shape[1]:].tolist()
    text = proc.decode(own, skip_special_tokens=True).strip()
    if text != truth[i]:
        continue
    target = proc.tokenizer(truth[i], add_special_tokens=False)['input_ids'] + [eos]
    inp = inputs(img)
    l_own, extra = loss_of(inp, own)
    l_target, _ = loss_of(inputs(img), target)
    turned = img.rotate(random.uniform(-1.5, 1.5), resample=Image.BICUBIC, fillcolor=(255, 255, 255), translate=(2, 1))
    l_turned, _ = loss_of(inputs(turned), target)
    print(f'{i}: {truth[i]!r}\n  generated ids {own}\n  target ids    {target}\n  loss own {l_own:.3f}  target {l_target:.3f}  turned {l_turned:.3f}  per-token extra inputs {extra}', flush=True)
    shown += 1
    if shown == 5:
        break
print('diag done')
