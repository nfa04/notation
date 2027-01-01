# Scores the judged sheets of run_test.dart. Usage: score.py OUT_DIR [OUT_DIR ...]
# In the column "verdict" every line says right or wrong. The bars are fixed: see README.md.
import csv, json, math, os, sys

RIGHT_RELATIONS = 0.80  # at least
WRONG_MERGES = 0.05     # at most


def wilson(k, n, z=1.96):
    """The 95 % interval of a share k of n."""
    p = k / n
    mid = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z / (1 + z * z / n) * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return max(0.0, mid - half), min(1.0, mid + half)


def read(dirs, name):
    rows = []
    for d in dirs:
        with open(os.path.join(d, name), newline='', encoding='utf-8-sig') as f:
            for line, row in enumerate(csv.DictReader(f), 2):
                v = row['verdict'].strip().lower()
                if v not in ('', 'right', 'wrong'):
                    sys.exit(f'{d}/{name}, line {line}: verdict "{v}" is neither right nor wrong')
                rows.append({**row, 'verdict': v})
    return rows


def report(title, rows, count, bar=None, at_least=True):
    print(f'\n{title}')
    for key in sorted({(r['language'], r['model']) for r in rows}):
        part = [r for r in rows if (r['language'], r['model']) == key]
        judged = [r for r in part if r['verdict']]
        line = f'  {key[0]:4} {key[1]:32} judged {len(judged)} of {len(part)}'
        if judged:
            k, n = sum(r['verdict'] == count for r in judged), len(judged)
            low, high = wilson(k, n)
            line += f'   {count} {100 * k / n:5.1f} %  (95 %: {100 * low:.1f} to {100 * high:.1f})'
            if bar is not None:
                if n < len(part):
                    line += '   bar: not decided, not everything is judged'
                else:
                    line += '   bar: ' + ('met' if (k / n >= bar if at_least else k / n <= bar) else 'NOT met')
        print(line)


dirs = sys.argv[1:]
if not dirs:
    sys.exit('usage: score.py OUT_DIR [OUT_DIR ...]')
report(f'Relations judged right (bar: at least {RIGHT_RELATIONS:.0%})', read(dirs, 'relations.csv'), 'right', RIGHT_RELATIONS)
merges = read(dirs, 'merges.csv')
report(f'Merges judged wrong (bar: at most {WRONG_MERGES:.0%})', merges, 'wrong', WRONG_MERGES, at_least=False)
# (the same name in two notes is the easy majority and would hide the others: the bar holds for these by themselves too)
report(f'Merges of different names judged wrong (bar: at most {WRONG_MERGES:.0%})', [r for r in merges if r['how'] != 'same name'], 'wrong', WRONG_MERGES, at_least=False)
for how in sorted({r['how'] for r in merges}):
    report(f'  of all merges, {how}', [r for r in merges if r['how'] == how], 'wrong')
report('Concepts judged right (no bar)', read(dirs, 'concepts.csv'), 'right')
# (folders written before there were other names have no such sheet)
with_aliases = [d for d in dirs if os.path.exists(os.path.join(d, 'aliases.csv'))]
if with_aliases:
    report('Other names judged right (no bar)', read(with_aliases, 'aliases.csv'), 'right')
print('\nWhat the gate dropped')
for d in dirs:
    with open(os.path.join(d, 'stats.json'), encoding='utf-8') as f:
        for s in json.load(f):
            other = s['relationsWritten'] - s['relationsQuoteNotFound'] - s['relationsKept']
            print(f"  {s['language']:4} {s['model']:32} relations written {s['relationsWritten']}, quote not found {s['relationsQuoteNotFound']}, "
                  f"dropped otherwise or said twice {other}, kept {s['relationsKept']}; concepts written {s['conceptsWritten']}, "
                  f"quote not found {s['conceptsQuoteNotFound']}; unread windows {s['unreadWindows']}")
            if 'relationsChecked' in s:
                print(f"       checked {s['relationsChecked']}, turned {s['relationsTurned']}, dropped {s['relationsDroppedByCheck']}, "
                      f"unanswered {s['relationsUnanswered']}; other names written {s['otherNamesWritten']}, kept {s['otherNamesKept']}")
