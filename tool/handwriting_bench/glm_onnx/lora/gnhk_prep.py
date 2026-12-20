"""Turns GNHK (GoodNotes Handwriting Kollection, CC BY 4.0: Lee, Chung, Lee, ICDAR 2021) test pages into line pictures in the layout
the other scripts read (OUT/truth.json + OUT/pictures/ID.png). Runs on a Colab VM of its own, never on the laptop: the dataset is
handled only there.   python gnhk_prep.py ZIP OUT [MAX_LINES]
Only .jpg and .json members are read (with Python's zipfile, which refuses paths that leave the folder). A page's JSON lists words
with a polygon and a line index; a line = the box around its words (a margin of 8 px), its text = the words joined by spaces. Lines
with a word GNHK marks as illegible or not text (%...%) are left out."""
import io, json, os, random, sys, zipfile
from PIL import Image

ZIP, OUT = sys.argv[1], sys.argv[2]
MAX = int(sys.argv[3]) if len(sys.argv) > 3 else 300
os.makedirs(f'{OUT}/pictures', exist_ok=True)
z = zipfile.ZipFile(ZIP)
inner = [m for m in z.namelist() if m.lower().endswith('test_data.zip')]
if inner:   # (the copy is a zip of two zips, test_data.zip and train_data.zip: only the test pages are used)
    z = zipfile.ZipFile(io.BytesIO(z.read(inner[0])))
members = [m for m in z.namelist() if m.lower().endswith(('.jpg', '.jpeg', '.json'))]
print('members', len(members), 'e.g.', members[:4], flush=True)
jsons = sorted(m for m in members if m.endswith('.json') and '/test' in m.lower())
if not jsons:
    jsons = sorted(m for m in members if m.endswith('.json'))
print('pages (json)', len(jsons), flush=True)
lines = []
for j in jsons:
    stem = j[:-5]
    img_name = next((stem + e for e in ('.jpg', '.jpeg', '.JPG') if stem + e in members), None)
    if img_name is None: continue
    words = json.loads(z.read(j))
    by = {}
    for w in words:
        by.setdefault(w.get('line_idx'), []).append(w)
    for idx, ws in by.items():
        texts = [w['text'] for w in ws]
        if any('%' in t for t in texts) or not texts: continue
        xs = [w['polygon'][k] for w in ws for k in ('x0', 'x1', 'x2', 'x3')]
        ys = [w['polygon'][k] for w in ws for k in ('y0', 'y1', 'y2', 'y3')]
        ws_sorted = sorted(ws, key=lambda w: min(w['polygon'][k] for k in ('x0', 'x1', 'x2', 'x3')))
        lines.append((img_name, idx, (min(xs), min(ys), max(xs), max(ys)), ' '.join(w['text'] for w in ws_sorted)))
print('usable lines', len(lines), flush=True)
random.Random(7).shuffle(lines)
truth, cache = {}, {}
for img_name, idx, (x0, y0, x1, y1), text in lines[:MAX]:
    if img_name not in cache:
        cache.clear(); cache[img_name] = Image.open(io.BytesIO(z.read(img_name))).convert('RGB')
    im = cache[img_name]
    box = (max(0, x0 - 8), max(0, y0 - 8), min(im.width, x1 + 8), min(im.height, y1 + 8))
    if box[2] - box[0] < 20 or box[3] - box[1] < 10: continue
    crop = im.crop(box)
    if crop.height > 160: crop = crop.resize((max(1, round(crop.width * 160 / crop.height)), 160))
    lid = f"{os.path.basename(img_name).rsplit('.', 1)[0]}_{idx}"
    crop.save(f'{OUT}/pictures/{lid}.png'); truth[lid] = text
json.dump(truth, open(f'{OUT}/truth.json', 'w'), ensure_ascii=False, indent=0)
print('written', len(truth), 'lines', flush=True)
