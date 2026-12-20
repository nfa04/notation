"""Where the reader's errors on GNHK lines come from, in numbers only (no line texts are printed, so nothing of the dataset leaves
the Colab VM).   python gnhk_breakdown.py DATA OUT   (DATA/truth.json, OUT/repick_live.json from repick_live.py)"""
import json, re, sys, statistics
import Levenshtein

DATA, OUT = sys.argv[1], sys.argv[2]
truth = json.load(open(f'{DATA}/truth.json'))
runs = json.load(open(f'{OUT}/repick_live.json'))


def norm(t):
    t = re.sub(r'\s+', ' ', t).strip()
    return t


for name, got in runs.items():
    ids = sorted(got)
    d = {i: Levenshtein.distance(norm(truth[i]), norm(got[i])) for i in ids}
    n = {i: max(1, len(norm(truth[i]))) for i in ids}
    total = sum(d.values()); chars = sum(n.values())
    per = sorted((d[i] / n[i] for i in ids), reverse=True)
    worst = sorted(ids, key=lambda i: -d[i])
    latex = sum(bool(re.search(r'\\[a-zA-Z]|\$', got[i])) for i in ids)
    long_ = sum(len(norm(got[i])) > 2 * n[i] + 10 for i in ids)
    print(f'{name}: CER {100 * total / chars:.1f} %, median line CER {100 * statistics.median(per):.1f} %, '
          f'share of errors in the worst 10 lines {100 * sum(d[i] for i in worst[:10]) / max(1, total):.0f} %, '
          f'CER without the worst 10 {100 * sum(d[i] for i in worst[10:]) / sum(n[i] for i in worst[10:]):.1f} %, '
          f'lines read 2x too long {long_}, lines read as LaTeX {latex}, lines over 50 % CER {sum(p > .5 for p in per)}')

base = runs.get('reading')
if base:
    for name, got in runs.items():
        if name == 'reading': continue
        dist = lambda r, i: Levenshtein.distance(norm(truth[i]), norm(r[i]))
        better = sum(dist(got, i) < dist(base, i) for i in got); worse = sum(dist(got, i) > dist(base, i) for i in got)
        print(f'{name} vs reading: {better} lines better, {worse} lines worse, '
              f'{sum(dist(base, i) - dist(got, i) for i in got)} characters fewer wrong')
