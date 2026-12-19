"""Measures the word bias (lib/ink/glm_word_bias.dart, ported to a LogitsProcessor here) on the lines in DATA, at several strengths.
Runs on a GPU machine (Colab). The words are public lists only: the 30,000 most common words of German and English from
hermitdave/FrequencyWords (the lists the app's spell checker downloads), never words from the person's notes.

  python bias_eval.py DATA OUT
"""
import json, os, re, sys, unicodedata, urllib.request

import torch
from PIL import Image
from rapidfuzz.distance import Levenshtein
from transformers import AutoModelForImageTextToText, AutoProcessor, LogitsProcessor, LogitsProcessorList

DATA, OUT = sys.argv[1], sys.argv[2]
os.makedirs(OUT, exist_ok=True)
MODEL, PROMPT = 'zai-org/GLM-OCR', 'Text Recognition:'
ORDINARY, ENDS = 59246, (59246, 59253)
STRENGTHS = tuple(float(x) for x in os.environ.get('STRENGTHS', '0,0.75,1.5,2.5,4').split(','))
# END_BOOST=0: only the tokens that go on with a known word are steered, ending a word is not (it split unknown words at a known
# beginning: Shootcut -> Shoot cut)
END_BOOST = os.environ.get('END_BOOST', '1') != '0'
COMMON = 30000
truth = json.load(open(f'{DATA}/truth.json'))
ids = sorted(truth)


def norm(t):  # (score.py's, without -l)
    t = unicodedata.normalize('NFC', t)
    t = t.replace('₁', '1').replace('₂', '2').replace('∈', 'ε')
    t = re.sub(r'[→⟶➔➜⇒]|-{1,2}>|–>|—>', '->', t)
    t = t.replace('·', '.').replace('⋅', '.').replace('•', '.').replace('’', "'").replace('–', '-').replace('—', '-')
    t = re.sub(r'\s+', ' ', t).strip()
    t = re.sub(r'\s*([:;,.!?)])', r'\1', t)
    return re.sub(r'\(\s+', '(', t)


def word_byte(b):
    return 48 <= b <= 57 or 65 <= b <= 90 or 97 <= b <= 122 or b in (0x27, 0x2D) or b >= 0x80


def byte_alphabet():
    out, n = {}, 0
    for b in range(256):
        if 33 <= b <= 126 or 161 <= b <= 172 or 174 <= b <= 255:
            out[chr(b)] = b
        else:
            out[chr(256 + n)] = b
            n += 1
    return out


words = []
for code in ('de', 'en'):
    url = f'https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/{code}/{code}_50k.txt'
    lines = urllib.request.urlopen(url).read().decode('utf-8').split('\n')
    words += [l.split(' ')[0].strip() for l in lines if l.strip()][:COMMON]
END = object()
lexicon = {}
for w in words:
    for form in {w, w.lower(), w[:1].upper() + w[1:]}:
        b = form.encode('utf-8')
        if not 2 <= len(b) <= 48 or not all(word_byte(x) for x in b):
            continue
        node = lexicon
        for x in b:
            node = node.setdefault(x, {})
        node[END] = True

proc = AutoProcessor.from_pretrained(MODEL)
alphabet = byte_alphabet()
token_bytes = {}
token_trie = {}
for i in range(ORDINARY):
    piece = proc.tokenizer.convert_ids_to_tokens(i)
    b = bytes(alphabet[c] for c in (piece or '') if c in alphabet)
    if not b:
        continue
    token_bytes[i] = b
    if word_byte(b[0]):
        node = token_trie
        for x in b:
            node = node.setdefault(x, {})
        node[END] = i
print('known words', len(words), 'Subtraktion known:', 'Subtraktion' in words or 'subtraktion' in words, flush=True)


def all_tokens(node, out):
    for k, v in node.items():
        if k is END:
            out.append(v)
        else:
            all_tokens(v, out)


def walk(tnode, lnode, out):
    for b, child in tnode.items():
        if b is END:
            continue
        if word_byte(b):
            l2 = lnode.get(b)
            if l2 is None:
                continue
            if END in child:
                out.append(child[END])
            walk(child, l2, out)
        elif END in lnode:
            all_tokens(child, out)


class WordBias(LogitsProcessor):
    def __init__(self, start, strength, ends):
        self.start, self.strength, self.ends = start, strength, ends

    def __call__(self, input_ids, scores):
        if self.strength == 0:
            return scores
        node, in_word = None, False
        for t in input_ids[0, self.start:].tolist():
            b = token_bytes.get(t)
            if b is None:
                node, in_word = None, False
                continue
            for x in b:
                if not word_byte(x):
                    node, in_word = None, False
                    continue
                if not in_word:
                    in_word, node = True, lexicon
                if node is not None:
                    node = node.get(x)
        if not in_word or node is None:
            return scores
        out = []
        walk(token_trie, node, out)
        is_word = END in node
        if not out and not is_word:
            return scores
        scores = scores.clone()
        if out:
            scores[0, torch.tensor(out, device=scores.device)] += self.strength
        if is_word and END_BOOST:
            scores[0] += self.strength * self.ends
        return scores


model = AutoModelForImageTextToText.from_pretrained(MODEL, dtype=torch.bfloat16).cuda().eval()
ends = torch.zeros(model.config.text_config.vocab_size if hasattr(model.config, 'text_config') else 59392, device='cuda')
for i, b in token_bytes.items():
    if not word_byte(b[0]):
        ends[i] = 1
for e in ENDS:
    ends[e] = 1


@torch.no_grad()
def read(i, strength):
    img = Image.open(f'{DATA}/pictures/{i}.png').convert('RGB')
    msgs = [{'role': 'user', 'content': [{'type': 'image', 'image': img}, {'type': 'text', 'text': PROMPT}]}]
    inp = proc.apply_chat_template(msgs, add_generation_prompt=True, tokenize=True, return_dict=True, return_tensors='pt')
    inp.pop('token_type_ids', None)
    inp = inp.to('cuda')
    n = inp['input_ids'].shape[1]
    gen = model.generate(**inp, max_new_tokens=120, do_sample=False, logits_processor=LogitsProcessorList([WordBias(n, strength, ends)]))
    return proc.decode(gen[0][n:], skip_special_tokens=True).strip()


results = {}
for s in STRENGTHS:
    got = {i: read(i, s) for i in ids}
    results[str(s)] = got
    e = sum(Levenshtein.distance(norm(truth[i]), norm(got[i])) for i in ids)
    n = sum(len(norm(truth[i])) for i in ids)
    ok = sum(norm(truth[i]) == norm(got[i]) for i in ids)
    print(f'strength {s}: CER {e / n * 100:.1f} %, {ok}/{len(ids)} exact', flush=True)
    json.dump(results, open(f'{OUT}/bias{"" if END_BOOST else "_noend"}.json', 'w'), ensure_ascii=False, indent=1)
best = min(STRENGTHS[1:], key=lambda s: sum(Levenshtein.distance(norm(truth[i]), norm(results[str(s)][i])) for i in ids))
print(f'\n=== lines that changed at strength {best} ===')
for i in ids:
    a, b = results[str(STRENGTHS[0])][i], results[str(best)][i]
    if norm(a) != norm(b):
        print(f'{i}\n   truth: {truth[i]}\n   plain: {a}\n   bias : {b}')
print('bias done')
