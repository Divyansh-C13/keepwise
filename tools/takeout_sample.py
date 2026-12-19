"""Pick a stratified ~500-file test set from the Takeout index and extract only those members
(plus their Takeout JSON sidecars) via HTTP range reads."""
import json, os, random, re, sys, collections, concurrent.futures as cf, io, zipfile
sys.path.insert(0, os.path.dirname(__file__))
from takeout_index import HTTPRangeFile, BASE

random.seed(42)
rows = json.load(open('.takeout_index.json'))
IMG = ('.jpg', '.jpeg', '.png', '.heic', '.webp')
VID = ('.mp4', '.mov', '.3gp')
ext = lambda r: os.path.splitext(r['name'])[1].lower()
album = lambda r: r['name'].split('/')[2]
is_wa = lambda r: re.search(r'WA\d{4}', r['name']) is not None
imgs = [r for r in rows if ext(r) in IMG]
vids = [r for r in rows if ext(r) in VID]

pick = []
def take(pool, n):
    pool = [r for r in pool if r not in pick]
    pick.extend(random.sample(pool, min(n, len(pool))))

take([r for r in imgs if is_wa(r)], 40)                                  # WhatsApp images
take([r for r in vids if is_wa(r) and r['size'] < 30e6], 30)               # WhatsApp videos
take([r for r in imgs if ext(r) == '.heic'], 24)                           # iPhone HEIC
quota = {'Photos from 2026': 50, 'Photos from 2023': 33, 'Photos from 2024': 1, '6 photos': 150,
         'papa photos': 80, '3 winy': 3, 'Retirement': 40, 'AA & AY Wedding': 90, 'Saloni_s Wedding': 11, 'Untitled': 3}
for a, n in quota.items():
    take([r for r in imgs if album(r) == a and not is_wa(r)], n)
take([r for r in vids if not is_wa(r) and r['size'] < 80e6], 20)           # other short videos

# matching Takeout JSON sidecars: same folder (any zip), name = media name + ".supplemental-metadata.json" (Google may truncate)
jsons = collections.defaultdict(list)
for r in rows:
    if r['name'].endswith('.json'):
        jsons[os.path.dirname(r['name'])].append(r)
side = []
for r in pick:
    base = os.path.basename(r['name'])
    cands = [j for j in jsons[os.path.dirname(r['name'])] if os.path.basename(j['name']).startswith(base + '.')]
    if not cands:
        cands = [j for j in jsons[os.path.dirname(r['name'])] if '.supplemental' not in base and
                 os.path.basename(j['name']).startswith(base[:30]) and len(os.path.basename(j['name'])) >= 46]
    if cands: side.append(sorted(cands, key=lambda j: len(j['name']))[0])
todo = pick + side
print(f"media {len(pick)}  sidecars {len(side)}  download {sum(r['size'] for r in todo)/1e9:.2f} GB")
print(collections.Counter(album(r) for r in pick).most_common())
if '--dry' in sys.argv: sys.exit()

out = os.path.expanduser('~/Keepwise/testset')
byzip = collections.defaultdict(list)
for r in todo: byzip[r['zip']].append(r)
def extract(zname):
    f = io.BufferedReader(HTTPRangeFile(BASE + zname), buffer_size=16 << 20)
    n = 0
    with zipfile.ZipFile(f) as z:
        for r in byzip[zname]:
            dest = os.path.join(out, *r['name'].split('/')[2:])
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            if os.path.exists(dest) and os.path.getsize(dest) == r['size']:
                continue
            with z.open(r['name']) as src, open(dest, 'wb') as dst:
                while chunk := src.read(16 << 20): dst.write(chunk)
            n += 1
    return n
with cf.ThreadPoolExecutor(10) as ex:
    print('extracted', sum(ex.map(extract, byzip)))
