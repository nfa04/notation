"""Writer adaptation spike: does a small LoRA on GLM-OCR's text decoder, trained on some of one person's lines, read their other lines better?
Runs on a GPU machine (Colab), never on the laptop. 3 folds over the lines in DATA (truth.json: id -> text, pictures/ID.png as the app
draws them); for each fold and setting: a fresh LoRA, trained on the other two folds, the held-out fold read after 2, 4 and 8 passes;
the model without adapter is the baseline. Vision encoder frozen (only the language model gets LoRA).

  python spike.py DATA OUT

Writes OUT/results.json (every reading) and prints CER per setting. The normalisation is score.py's (LaTeX counts as errors).
Needs: transformers 5.x (GLM-OCR), peft, rapidfuzz, pillow, torch with CUDA.
"""
import json, math, os, random, re, sys, time, unicodedata

import torch
from PIL import Image
from rapidfuzz.distance import Levenshtein
from transformers import AutoModelForImageTextToText, AutoProcessor
from peft import LoraConfig, get_peft_model

DATA, OUT = sys.argv[1], sys.argv[2]
os.makedirs(OUT, exist_ok=True)
MODEL = 'zai-org/GLM-OCR'
PROMPT = 'Text Recognition:'
SEED = 7
FOLDS = 3
EVAL_AT = (2, 4, 8)
SETTINGS = {
    # name: (rank, alpha, which layers, learning rate)
    'qv_r8': (8, 16, r'.*language_model.*\.(q_proj|v_proj)$', 2e-4),
    'all_r16': (16, 32, r'.*language_model.*\.(q_proj|k_proj|v_proj|o_proj|gate_up_proj|down_proj)$', 1e-4),
}
ACCUMULATE = 4

truth = json.load(open(f'{DATA}/truth.json'))
ids = sorted(truth)
random.Random(SEED).shuffle(ids)
folds = [ids[i::FOLDS] for i in range(FOLDS)]


def norm(t):  # (score.py's, without -l)
    t = unicodedata.normalize('NFC', t)
    t = t.replace('₁', '1').replace('₂', '2').replace('∈', 'ε')
    t = re.sub(r'[→⟶➔➜⇒]|-{1,2}>|–>|—>', '->', t)
    t = t.replace('·', '.').replace('⋅', '.').replace('•', '.').replace('’', "'").replace('–', '-').replace('—', '-')
    t = re.sub(r'\s+', ' ', t).strip()
    t = re.sub(r'\s*([:;,.!?)])', r'\1', t)
    t = re.sub(r'\(\s+', '(', t)
    return t


def cer(pairs):
    e = n = ok = 0
    for g, p in pairs:
        g, p = norm(g), norm(p)
        e += Levenshtein.distance(g, p)
        n += len(g)
        ok += g == p
    return e / max(n, 1), ok


proc = AutoProcessor.from_pretrained(MODEL)
base = AutoModelForImageTextToText.from_pretrained(MODEL, dtype=torch.bfloat16).cuda().eval()
# (GLM-OCR ends a reading with <|user|> (59253), not <|endoftext|> (59246, the first of generation_config's ends): training on the
# latter cost a loss of 4 to 11 on the last token of lines it already read right, and the adapter had to learn to stop anew)
eos = 59253
print('end token', proc.tokenizer.convert_ids_to_tokens(eos), flush=True)
names = [n for n, _ in base.named_modules()]
print('modules like q_proj:', [n for n in names if n.endswith('q_proj')][:3], flush=True)


def picture(i, augment=False):
    img = Image.open(f'{DATA}/pictures/{i}.png').convert('RGB')
    if augment:
        # (a little of what changes between two writings of one hand: a slight turn and shift)
        img = img.rotate(random.uniform(-1.5, 1.5), resample=Image.BICUBIC, fillcolor=(255, 255, 255), translate=(random.randint(-3, 3), random.randint(-2, 2)))
    return img


def inputs(img):
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': img}, {'type': 'text', 'text': PROMPT}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    inp.pop('token_type_ids', None)
    return inp


@torch.no_grad()
def read(model, lines):
    model.eval()
    out = {}
    for i in lines:
        inp = inputs(picture(i)).to('cuda')
        gen = model.generate(**inp, max_new_tokens=120, do_sample=False)
        out[i] = proc.decode(gen[0][inp['input_ids'].shape[1]:], skip_special_tokens=True).strip()
    return out


def example(i):
    inp = inputs(picture(i, augment=True))
    target = proc.tokenizer(truth[i], add_special_tokens=False)['input_ids'] + [eos]
    n = inp['input_ids'].shape[1]
    t = torch.tensor([target])
    batch = dict(inp)
    batch['input_ids'] = torch.cat([inp['input_ids'], t], 1)
    batch['attention_mask'] = torch.cat([inp['attention_mask'], torch.ones_like(t)], 1)
    for k, v in inp.items():
        # (any other per-token input, such as which tokens are the picture's, goes on with zeros: the target is text)
        if k not in ('input_ids', 'attention_mask') and torch.is_tensor(v) and v.dim() == 2 and v.shape[1] == n:
            batch[k] = torch.cat([v, torch.zeros_like(t)], 1)
    labels = torch.full_like(batch['input_ids'], -100)
    labels[0, n:] = t[0]
    batch['labels'] = labels
    return {k: (v.to('cuda') if torch.is_tensor(v) else v) for k, v in batch.items()}


results = {'folds': folds, 'baseline': {}, 'adapted': {}}
started = time.time()
results['baseline'] = read(base, ids)
b_cer, b_ok = cer([(truth[i], results['baseline'][i]) for i in ids])
print(f'baseline: CER {b_cer * 100:.1f} %, {b_ok}/{len(ids)} exact ({time.time() - started:.0f} s)', flush=True)

for setting, (rank, alpha, pattern, lr) in SETTINGS.items():
    for f in range(FOLDS):
        held = folds[f]
        train = [i for g in range(FOLDS) if g != f for i in folds[g]]
        config = LoraConfig(r=rank, lora_alpha=alpha, lora_dropout=0.05, target_modules=pattern, bias='none')
        model = get_peft_model(base, config)
        if f == 0:
            model.print_trainable_parameters()
        opt = torch.optim.AdamW([p for p in model.parameters() if p.requires_grad], lr=lr, weight_decay=0.0)
        step_time = []
        for epoch in range(1, max(EVAL_AT) + 1):
            model.train()
            order = train[:]
            random.Random(SEED * 100 + epoch).shuffle(order)
            loss_sum = 0.0
            for k, i in enumerate(order):
                t0 = time.time()
                loss = model(**example(i)).loss
                (loss / ACCUMULATE).backward()
                loss_sum += loss.item()
                if (k + 1) % ACCUMULATE == 0 or k == len(order) - 1:
                    opt.step()
                    opt.zero_grad()
                torch.cuda.synchronize()
                step_time.append(time.time() - t0)
            print(f'{setting} fold {f} epoch {epoch}: loss {loss_sum / len(order):.3f}, {sum(step_time[-len(order):]) / len(order) * 1000:.0f} ms/line', flush=True)
            if epoch in EVAL_AT:
                got = read(model, held)
                results['adapted'].setdefault(f'{setting}@{epoch}', {}).update(got)
                c, ok = cer([(truth[i], got[i]) for i in held])
                bc, bok = cer([(truth[i], results['baseline'][i]) for i in held])
                print(f'  held-out fold {f} after {epoch}: CER {c * 100:.1f} % (baseline {bc * 100:.1f} %), exact {ok}/{len(held)} (baseline {bok})', flush=True)
        model = model.unload()  # (the base weights back, without this adapter)
        base = model
        json.dump(results, open(f'{OUT}/results.json', 'w'), ensure_ascii=False, indent=1)

print('\n=== all 68 lines, each read by the adapter that did not see it ===')
print(f'{"setting":16}{"CER":>8}{"exact":>8}')
print(f'{"baseline":16}{b_cer * 100:>7.1f}%{b_ok:>8}')
for name, got in results['adapted'].items():
    c, ok = cer([(truth[i], got[i]) for i in ids if i in got])
    print(f'{name:16}{c * 100:>7.1f}%{ok:>8}')
print('\n=== lines that changed (best setting) ===')
best = min(results['adapted'], key=lambda n: cer([(truth[i], results['adapted'][n][i]) for i in ids])[0])
for i in ids:
    a, b = results['baseline'][i], results['adapted'][best][i]
    if norm(a) != norm(b):
        print(f'{i}\n   truth   : {truth[i]}\n   baseline: {a}\n   {best:9}: {b}')
json.dump(results, open(f'{OUT}/results.json', 'w'), ensure_ascii=False, indent=1)
print(f'done in {(time.time() - started) / 60:.1f} min')
