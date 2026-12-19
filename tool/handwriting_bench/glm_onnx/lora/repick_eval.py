"""Dictionary re-pick of unsure words: does it read better if a word the model was unsure of (one of its tokens below log -0.5, the
app's yellow line) and that is no dictionary word is replaced by a dictionary word close in spelling, when the model itself finds
the line with that word almost as likely?  Runs on a GPU machine (Colab), never on the laptop.

  python repick_eval.py DATA OUT LANGS [ADAPTER]     DATA: truth.json + pictures/ID.png;  LANGS: e.g. de,en;  ADAPTER: a peft folder

Lexicon: the lists the app's spell check ranks with (hermitdave/FrequencyWords 2018, 50k words a language, CC BY-SA 4.0; only read
here, nothing is trained on them). Candidates: lexicon words within 2 edits (1 for words of up to 4 letters), in the reading's case.
Score of a line: the model's log probability of all its tokens and the end, given the picture (teacher-forced). A candidate wins if
its line scores at least the reading's minus MARGIN. Prints CER (score.py's normalisation) per margin and the lines that changed."""
import json, os, re, sys, unicodedata, urllib.request
import torch
from PIL import Image
from rapidfuzz.distance import Levenshtein
from rapidfuzz import process as rf_process
from transformers import AutoModelForImageTextToText, AutoProcessor

DATA, OUT, LANGS = sys.argv[1], sys.argv[2], sys.argv[3].split(',')
ADAPTER = sys.argv[4] if len(sys.argv) > 4 else None
os.makedirs(OUT, exist_ok=True)
MODEL, PROMPT, EOS, UNSURE = 'zai-org/GLM-OCR', 'Text Recognition:', 59253, -0.5
MARGINS = (0.0, 1.0, 2.0, 3.0, 5.0)

lex = set()
for code in LANGS:
    path = f'{OUT}/{code}_50k.txt'
    if not os.path.exists(path):
        urllib.request.urlretrieve(f'https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/{code}/{code}_50k.txt', path)
    for line in open(path, encoding='utf-8'):
        w = line.split(' ')[0].strip()
        if len(w) >= 2 and re.fullmatch(r"[\w'-]+", w) and not any(c.isdigit() for c in w):
            lex.add(w.lower())
lexlist = sorted(lex)
print('lexicon', len(lexlist), flush=True)

truth = json.load(open(f'{DATA}/truth.json'))
ids = sorted(truth)
proc = AutoProcessor.from_pretrained(MODEL)
model = AutoModelForImageTextToText.from_pretrained(MODEL, dtype=torch.bfloat16).cuda().eval()
if ADAPTER:
    from peft import PeftModel
    model = PeftModel.from_pretrained(model, ADAPTER).eval()
tok = proc.tokenizer


def norm(t):  # (score.py's, without -l)
    t = unicodedata.normalize('NFC', t)
    t = t.replace('₁', '1').replace('₂', '2').replace('∈', 'ε')
    t = re.sub(r'[→⟶➔➜⇒]|-{1,2}>|–>|—>', '->', t)
    t = t.replace('·', '.').replace('⋅', '.').replace('•', '.').replace('’', "'").replace('–', '-').replace('—', '-')
    t = re.sub(r'\s+', ' ', t).strip()
    t = re.sub(r'\s*([:;,.!?)])', r'\1', t)
    t = re.sub(r'\(\s+', '(', t)
    return t


def cer(got):
    e = sum(Levenshtein.distance(norm(truth[i]), norm(got[i])) for i in ids)
    return 100 * e / sum(len(norm(truth[i])) for i in ids), sum(norm(truth[i]) == norm(got[i]) for i in ids)


def prompt_of(i):
    img = Image.open(f'{DATA}/pictures/{i}.png').convert('RGB')
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': img}, {'type': 'text', 'text': PROMPT}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    inp.pop('token_type_ids', None)
    return inp.to('cuda')


@torch.no_grad()
def read(inp):
    gen = model.generate(**inp, max_new_tokens=120, do_sample=False, output_scores=True, return_dict_in_generate=True)
    seq = gen.sequences[0][inp['input_ids'].shape[1]:].tolist()
    lps = [torch.log_softmax(s[0].float(), -1)[t].item() for s, t in zip(gen.scores, seq)]
    while seq and seq[-1] in (EOS, 59246):
        seq.pop(); lps.pop()
    return seq, lps


@torch.no_grad()
def scores(inp, texts):
    """log P(text tokens + end | picture) for each text, in batches."""
    out = []
    n = inp['input_ids'].shape[1]
    for k in range(0, len(texts), 16):
        part = texts[k:k + 16]
        for t in part:
            target = tok(t, add_special_tokens=False)['input_ids'] + [EOS]
            tt = torch.tensor([target], device='cuda')
            batch = dict(inp)
            batch['input_ids'] = torch.cat([inp['input_ids'], tt], 1)
            batch['attention_mask'] = torch.cat([inp['attention_mask'], torch.ones_like(tt)], 1)
            for key, v in inp.items():
                if key not in ('input_ids', 'attention_mask') and torch.is_tensor(v) and v.dim() == 2 and v.shape[1] == n:
                    batch[key] = torch.cat([v, torch.zeros_like(tt)], 1)
            logits = model(**batch).logits[0, n - 1:-1].float()
            out.append(torch.log_softmax(logits, -1).gather(1, tt[0][:, None]).sum().item())
    return out


def unsure_words(seq, lps):
    """(start, end) character spans in the decoded text of words with a token below UNSURE, and the text."""
    text, spans, pos, bad = '', [], [], []
    for t, lp in zip(seq, lps):
        piece = tok.decode([t])
        pos.append((len(text), len(text) + len(piece))); bad.append(lp < UNSURE)
        text += piece
    for m in re.finditer(r"[^\W\d_]+(?:-[^\W\d_]+)*", text):
        if any(b and a0 < m.end() and a1 > m.start() for (a0, a1), b in zip(pos, bad)):
            spans.append((m.start(), m.end()))
    return text, spans


def cased(c, like):
    if like.isupper() and len(like) > 1: return c.upper()
    if like[:1].isupper(): return c[:1].upper() + c[1:]
    return c


base, picked = {}, {m: {} for m in MARGINS}
changes = {m: [] for m in MARGINS}
for i in ids:
    inp = prompt_of(i)
    seq, lps = read(inp)
    raw, spans = unsure_words(seq, lps)
    text = raw.strip(); base[i] = text
    # (spans were found in the unstripped text: find them again by word in the stripped one)
    words = []
    off = len(raw) - len(raw.lstrip())
    for a, b in spans:
        w = raw[a:b]
        if len(w) < 3 or w.lower() in lex: continue
        cands = [c for c, d, _ in rf_process.extract(w.lower(), lexlist, scorer=Levenshtein.distance, limit=40, score_cutoff=1 if len(w) <= 4 else 2)]
        if cands: words.append((a - off, b - off, w, [cased(c, w) for c in cands]))
    cur = {m: text for m in MARGINS}
    # word by word, from the end (spans stay valid), each decided against the line as it is then
    for a, b, w, cands in reversed(words):
        for m in MARGINS:
            line = cur[m]
            alts = [line[:a] + c + line[b:] for c in cands]
            s = scores(inp, [line] + alts)
            best = max(range(len(alts)), key=lambda k: s[k + 1])
            if s[best + 1] >= s[0] - m:
                cur[m] = alts[best]
                changes[m].append((i, w, cands[best], round(s[best + 1] - s[0], 2)))
    for m in MARGINS: picked[m][i] = cur[m]

c, ok = cer(base)
print(f'reading:      CER {c:.1f} %, {ok}/{len(ids)} exact', flush=True)
for m in MARGINS:
    c, ok = cer(picked[m])
    print(f'margin {m:3.1f}:   CER {c:.1f} %, {ok}/{len(ids)} exact, {len(changes[m])} words changed', flush=True)
best_m = min(MARGINS, key=lambda m: cer(picked[m])[0])
print(f'\n=== changes at margin {best_m} (word -> picked, score difference) ===')
for i, w, c2, d in changes[best_m]:
    print(f'  {w} -> {c2} ({d:+.2f})   truth: {truth[i][:80]}')
json.dump({'base': base, 'picked': {str(m): picked[m] for m in MARGINS}, 'changes': {str(m): changes[m] for m in MARGINS}},
          open(f'{OUT}/repick.json', 'w'), ensure_ascii=False, indent=0)
print('repick done', flush=True)
