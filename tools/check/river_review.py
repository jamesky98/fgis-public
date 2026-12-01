"""河川中心線來源的逐條檢視頁（2026-10-18 使用者決定逐條討論；決策紀錄第 20 條補充）。
讀 8 區裁切後的匯入檔（data/work/import_trnwtr_<RUN>/）與 OSM 原始檔，輸出 <OUT>/index.html：
每條水利署河川一張對照圖（H01 河道面、H02 河川線、同一條河的 OSM 線；附近其他水道灰色）與數字。唯讀，不連資料庫。
「同一條河的 OSM 線」＝OSM 的 name、alt_name、old_name 或所屬水道 relation 的名稱等於水利署名稱（北坑↔北坑溪 靠 relation 名稱）。

    python -I -X utf8 tools/check/river_review.py data/work/import_trnwtr_2026-10-17 data/raw/osm_water/2026-10-16_taichung_old8/osm_water.json data/work/river_check
"""
import csv
import html
import json
import sys
from collections import defaultdict
from shapely import wkb
from shapely.geometry import box
from shapely.ops import unary_union

csv.field_size_limit(2**31 - 1)
W, OSM_RAW, OUT = sys.argv[1], sys.argv[2], sys.argv[3]
feat = {}
with open(f'{W}/features.csv', encoding='utf-8') as f:
    for r in csv.DictReader(f):
        feat[r['key']] = r

# OSM 元素 → 所有名稱（自己的 name／alt_name／old_name，加上所屬水道 relation 的同樣三種）
els = json.load(open(OSM_RAW, encoding='utf-8'))['elements']


def tag_names(t):
    out = set()
    for k in ('name', 'alt_name', 'old_name'):
        for v in (t.get(k) or '').split(';'):
            if v.strip():
                out.add(v.strip())
    return out


el_names = defaultdict(set)
for e in els:
    el_names[f"{e['type']}/{e['id']}"] |= tag_names(e.get('tags') or {})
for e in els:
    t = e.get('tags') or {}
    if e['type'] == 'relation' and t.get('waterway'):
        for m in e.get('members') or []:
            el_names[f"{m['type']}/{m['ref']}"] |= tag_names(t)

h02, h01 = {}, {}
osm_named = defaultdict(list)      # 名稱（含別名）→ [(OSM 圖徵名稱, 線)]
osm_all = []                       # (名稱, 代碼, 線) 全部 OSM 中心線
h01_all = []
with open(f'{W}/geoms.csv', encoding='utf-8') as f:
    for r in csv.reader(f):
        fr = feat.get(r[0])
        if not fr:
            continue
        if r[2] not in ('H01', 'H02', 'H03') or r[1] not in ('centerline', 'surface'):
            continue
        g = wkb.loads(bytes.fromhex(r[5]))
        if r[2] == 'H02':
            h02[r[0]] = g
        elif r[2] == 'H01':
            h01[r[0]] = g
            h01_all.append(g)
        elif r[1] == 'centerline':
            osm_all.append((fr['name'], fr['code'], g))
            names = {fr['name']} if fr['name'] else set()
            for i in json.loads(fr['attrs']).get('osm_ids', []):
                names |= el_names.get(i, set())
            for nm in names:
                osm_named[nm].append((fr['name'] or '（無名）', g))

wra = [k for k, fr in feat.items() if fr['scheme'] == 'WRA_RIVER']


def share(a, b, d):
    if a is None or b is None or a.length == 0:
        return None
    return a.intersection(b.buffer(d)).length / a.length


def pct(v):
    return '—' if v is None else f'{v:.0%}'


def km(g):
    return '—' if g is None else f'{g.length / 1000:.1f}'


def nparts(g):
    return 0 if g is None else len(getattr(g, 'geoms', [g]))


rows = []
for k in wra:
    fr = feat[k]
    n = fr['name']
    a = h02.get(k)
    s = h01.get(k)
    matched = osm_named.get(n, []) if n else []
    b = unary_union([g for _, g in matched]) if matched else None
    osm_names = sorted({m for m, _ in matched})
    far = a.difference(b.buffer(300)) if a is not None and b is not None else None
    # 離同名 OSM 超過 300 m 的 H02，是否落在別條 OSM 水道上
    other = ''
    if far is not None and far.length > 0:
        near = defaultdict(float)
        for on, oc, og in osm_all:
            if on in osm_names:
                continue
            if og.distance(far) > 30:
                continue
            near[on or f'（無名 {oc.split("=")[1]}）'] += far.intersection(og.buffer(30)).length
        top = sorted(near.items(), key=lambda x: -x[1])[:3]
        other = '、'.join(f'{nm} {v:.0f} m' for nm, v in top if v >= 20)
    # 名稱不同、但大半落在這條河的河道面或水利署線旁的 OSM 有名稱水道（廓子溪↔廍子溪、麻園溪↔麻園頭溪 這類寫法差異）
    cand = defaultdict(float)
    ref = unary_union([g.buffer(30) for g in (s,) if g is not None] + [g.buffer(100) for g in (a,) if g is not None])
    if not ref.is_empty:
        for on, oc, og in osm_all:
            if not on or on in osm_names or og.distance(ref) > 0:
                continue
            cand[on] += og.intersection(ref).length
    tot = defaultdict(float)
    for on, oc, og in osm_all:
        if on in cand:
            tot[on] += og.length
    similar = '、'.join(f'{on}（{v / 1000:.1f} km，占該線 {v / tot[on]:.0%}）' for on, v in sorted(cand.items(), key=lambda x: -x[1])
                       if v >= 200 and v / tot[on] >= 0.3)
    if a is not None and b is not None:
        cat = 'A 兩邊都有'
    elif a is not None:
        cat = 'B 只有水利署線'
    elif b is not None:
        cat = 'C 水利署只有河道面，OSM 有同一條河的線'
    else:
        cat = 'D 只有水利署河道面'
    rows.append(dict(key=k, name=n or '（無名）', cat=cat, a=a, s=s, b=b, far=far, other=other,
                     n_osm=len(matched), osm_names=osm_names, similar=similar))
rows.sort(key=lambda r: (r['cat'], -(r['b'].length if r['b'] is not None else 0) - (r['a'].length if r['a'] is not None else 0)))


def svg(r):
    geoms = [g for g in (r['a'], r['s'], r['b']) if g is not None]
    x0, y0, x1, y1 = unary_union(geoms).bounds
    pad = max(300, 0.06 * max(x1 - x0, y1 - y0))
    x0, y0, x1, y1 = x0 - pad, y0 - pad, x1 + pad, y1 + pad
    W_PX = 520
    sc = W_PX / max(x1 - x0, y1 - y0)
    tol = 0.8 / sc
    frame = box(x0, y0, x1, y1)

    def pts(c):
        return ' '.join(f'{(x - x0) * sc:.1f},{(y1 - y) * sc:.1f}' for x, y in c)

    def lines(g, col, wd, extra=''):
        out = []
        g = g.simplify(tol)
        for p in getattr(g, 'geoms', [g]):
            if p.geom_type == 'LineString' and len(p.coords) > 1:
                out.append(f'<polyline points="{pts(p.coords)}" fill="none" stroke="{col}" stroke-width="{wd}" stroke-linecap="round" stroke-linejoin="round"{extra}/>')
        return out

    def polys(g, fill, stroke):
        out = []
        g = g.simplify(tol)
        for p in getattr(g, 'geoms', [g]):
            if p.geom_type == 'Polygon':
                out.append(f'<polygon points="{pts(p.exterior.coords)}" fill="{fill}" stroke="{stroke}" stroke-width="0.6"/>')
        return out

    out = [f'<svg viewBox="0 0 {(x1 - x0) * sc:.0f} {(y1 - y0) * sc:.0f}" width="{(x1 - x0) * sc:.0f}" height="{(y1 - y0) * sc:.0f}">',
           f'<rect width="100%" height="100%" fill="#fff"/>']
    for g in h01_all:                                   # 其他河道面：淡灰
        if g is not r['s'] and g.intersects(frame):
            out += polys(g.intersection(frame), '#ececec', '#d5d5d5')
    if r['s'] is not None:
        out += polys(r['s'], '#bfe3ff', '#7fb8e6')
    for on, oc, og in osm_all:                          # 其他 OSM 水道：灰
        if on not in r['osm_names'] and og.intersects(frame):
            out += lines(og.intersection(frame), '#9a9a9a', 1.2)
    if r['b'] is not None:
        out += lines(r['b'], '#1f5fd1', 2.4)
    if r['a'] is not None:
        out += lines(r['a'], '#e0301e', 2.4)
    bar = 1000 if (x1 - x0) > 3000 else 200
    yb = (y1 - y0) * sc - 12
    out.append(f'<line x1="10" y1="{yb}" x2="{10 + bar * sc:.1f}" y2="{yb}" stroke="#000" stroke-width="2"/>'
               f'<text x="10" y="{yb - 5}" font-size="12">{bar if bar < 1000 else 1} {"m" if bar < 1000 else "km"}</text>')
    out.append('</svg>')
    return '\n'.join(out)


cats = defaultdict(list)
for r in rows:
    cats[r['cat']].append(r)
doc = ['<!doctype html><html lang="zh-Hant"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">',
       '<title>河川中心線逐條檢視</title><style>',
       ':root{color-scheme:light}body{margin:0;padding:16px;background:#fafafa;color:#222;font-family:"Noto Sans TC","Microsoft JhengHei",sans-serif;font-size:14px}',
       'h1{font-size:20px}h2{font-size:17px;margin-top:28px;border-bottom:1px solid #ccc}',
       '.r{display:flex;flex-wrap:wrap;gap:16px;background:#fff;border:1px solid #ddd;border-radius:6px;padding:12px;margin:12px 0}',
       '.r svg{max-width:100%;max-height:80vh;width:auto;height:auto;border:1px solid #eee}.m{min-width:260px;flex:1}',
       'table{border-collapse:collapse}td{padding:2px 8px 2px 0;vertical-align:top}td:first-child{color:#666;white-space:nowrap}',
       '.lg span{display:inline-block;margin-right:14px}.sw{display:inline-block;width:20px;height:4px;vertical-align:middle;margin-right:4px}',
       '</style></head><body>',
       '<h1>河川中心線逐條檢視（8 區內）</h1>',
       '<p class="lg"><span><i class="sw" style="background:#bfe3ff;height:10px"></i>H01 水利署河道面</span>'
       '<span><i class="sw" style="background:#e0301e"></i>H02 水利署河川線</span>'
       '<span><i class="sw" style="background:#1f5fd1"></i>H03 OSM 同一條河的水道線</span>'
       '<span><i class="sw" style="background:#9a9a9a;height:2px"></i>其他 OSM 水道</span>'
       '<span><i class="sw" style="background:#ececec;height:10px"></i>其他河道面</span></p>',
       '<p>「H02 在 OSM 30／100／300 m 內」＝水利署線有多少比例的長度落在同名 OSM 線的該距離內（並行的程度）；'
       '「離 OSM 超過 300 m」那段若落在別條 OSM 水道上，列在最後一行。'
       '「同一條河」＝OSM 的名稱、別名或所屬水道 relation 的名稱等於水利署名稱。筏子溪已決定用 OSM（2026-10-18）。'
       '產生程式：tools/check/river_review.py。</p>']
for c in sorted(cats):
    doc.append(f'<h2>{html.escape(c)}（{len(cats[c])} 條）</h2>')
    for r in cats[c]:
        a, s, b = r['a'], r['s'], r['b']
        t = [('水利署線 H02', f'{km(a)} km，{nparts(a)} 段' if a is not None else '—'),
             ('OSM 同一條河的線', f'{km(b)} km，{nparts(b)} 段（{r["n_osm"]} 個 OSM 圖徵：{"、".join(r["osm_names"])}）' if b is not None else '—'),
             ('河道面 H01', f'{s.area / 1e4:.1f} 公頃' if s is not None else '—'),
             ('在河道面 30 m 內', f'H02 {pct(share(a, s, 30))}　OSM {pct(share(b, s, 30))}' if s is not None else '—'),
             ('H02 在 OSM 30／100／300 m 內', f'{pct(share(a, b, 30))}／{pct(share(a, b, 100))}／{pct(share(a, b, 300))}' if a is not None and b is not None else '—'),
             ('OSM 在 H02 100／300 m 內', f'{pct(share(b, a, 100))}／{pct(share(b, a, 300))}' if a is not None and b is not None else '—'),
             ('H02 離 OSM 超過 300 m', f'{r["far"].length:.0f} m' if r['far'] is not None else '—'),
             ('那段落在別條 OSM 水道上', r['other'] or '—'),
             ('名稱不同、但在這條河上的 OSM 線', r['similar'] or '—')]
        rows_html = ''.join(f'<tr><td>{html.escape(x)}</td><td>{html.escape(y)}</td></tr>' for x, y in t)
        doc.append(f'<div class="r"><div>{svg(r)}</div><div class="m"><h3>{html.escape(r["name"])}</h3><table>{rows_html}</table></div></div>')
doc.append('</body></html>')
open(f'{OUT}/index.html', 'w', encoding='utf-8').write('\n'.join(doc))
for c in sorted(cats):
    print(c, len(cats[c]), '：', '、'.join(r['name'] for r in cats[c]))
