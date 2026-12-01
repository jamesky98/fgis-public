"""依密度決定地標的出現級：兩種算法的離線模擬（決策紀錄第 38 條、試作分析紀錄 A08 的延續）。

不動資料庫。分兩步：
  1. dump：登入後從 GeoServer WFS 讀地標點圖層（pub.landmark_point，含重要建物的點）的分類、名稱、出現級、排序與位置，存成 JSON。
     之後換參數重算都不用再連線。
       .venv\\Scripts\\python tools\\analysis\\density_sim.py dump --base https://map.example.com --out data\\work\\density\\landmark_point.json
     帳密：環境變數 FGIS_USER、FGIS_PASSWORD；沒設時在終端機問（密碼不顯示）。檢視者帳號即可。
  2. run：讀 JSON，在記憶體裡套「現行（排法戊）」「格子配額」「排擠距離」，算各級的畫面負載。
       .venv\\Scripts\\python tools\\analysis\\density_sim.py run --data data\\work\\density\\landmark_point.json
       [--grid 128:4:24 ...] [--dist 40:12 ...] [--early 2] [--late 1]

規則（決策紀錄第 38 條）：
  - 重要地標（is_featured）照現在的設定，不參與計算，但占配額（格子）／先放進已出現的點（距離）。
  - 其他地標：分類給最早級、最晚級（由現行的級數換算：最早＝現行−early、最晚＝現行＋late；第一層（現行圖示 z14 以前、名稱 z15 以前）最晚＝現行），
    密度在範圍內決定；z17 起全部出現。名稱級不早於圖示級，最晚＝現行名稱級＋late（最多 z17）。
  - 同一格（距離法：同一級）裡的重要度：分類的最早級、最晚級（越早越重要）→ sort_key（小的優先）→ 名稱短的 → 圖徵編號
    （與 migration 0093 的 core.density_compute 相同；A13 第一版用「最早級 → 現行出現級 → …」，2026-11-17 改，見 A13 第 7 節）。
  - 格子配額：每一級把地圖切成 cell 像素的格子（和圖磚對齊，跨級是四分樹），從小比例尺往大：已出現的保留，
    先放到了最晚級的（不管配額），再依重要度補到配額為止。圖示依個數配額，名稱依字數配額（放不下的跳過、看下一個，長名稱比短名稱晚）；
    給了字級（--grid 的第 4 個參數）時名稱框也要和已標的不重疊（使用者 2026-11-17：同一格的名稱會疊在一起）。
  - 排擠距離：每一級，畫面上 radius 像素內沒有已出現的點才出現（到了最晚級的不管距離）；
    名稱：名稱框（字寬 × 字級，加圖示寬度）和已標的名稱框不重疊才標。
  - 負載 ＝ 圖示數 ＋ 名稱字數（radical_law.py 的定義）；只算地標點圖層（建物名稱 z17 才出現，各算法相同）。

只用標準函式庫。
"""
import argparse
import getpass
import json
import math
import os
import sys
import urllib.parse
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'check'))
import radical_law as rl  # noqa: E402
from martin_geoserver import http_get, login  # noqa: E402

WORLD = 20037508.342789244
Z_MIN, Z_MAX = 11, 17          # 自動決定 z11～z16，z17 全部出現
ZOOMS = range(Z_MIN, Z_MAX + 1)
# 試作分析紀錄 A08 第 6 節的三塊範圍（z14 圖磚）
WINDOWS = {'市中心': (14, 13684, 7059), '中密度': (14, 13686, 7057), '低密度': (14, 13681, 7059)}


def res(z):
    """z 級一個像素是幾公尺（EPSG:3857）"""
    return 2 * WORLD / (256 * 2 ** z)


# ---------------- dump ----------------
def dump(args):
    base = args.base.rstrip('/')
    if not os.environ.get('FGIS_USER') and sys.stdin.isatty():
        os.environ['FGIS_USER'] = input('檢視者以上的帳號：').strip()
    if os.environ.get('FGIS_USER') and not os.environ.get('FGIS_PASSWORD') and sys.stdin.isatty():
        os.environ['FGIS_PASSWORD'] = getpass.getpass(f'{os.environ["FGIS_USER"]} 的密碼：')
    if not (os.environ.get('FGIS_USER') and os.environ.get('FGIS_PASSWORD')):
        sys.exit('要登入（GeoServer 的資料服務未登入回 401）：設 FGIS_USER，密碼在終端機輸入')
    user = login(base, os.environ['FGIS_USER'], os.environ['FGIS_PASSWORD'])
    print(f'已登入：{user["username"]}（{user["role"]}）')
    props = ['id', 'name', 'short_name', 'label_field', 'type_code', 'sort_key', 'min_zoom', 'max_zoom', 'label_min_zoom',
             'is_featured', 'is_derived', 'town_code', 'geom']
    rows, start = [], 0
    while True:
        q = {'service': 'WFS', 'version': '2.0.0', 'request': 'GetFeature', 'typeNames': 'fgis:landmark_point',
             'outputFormat': 'application/json', 'propertyName': ','.join(props), 'srsName': 'EPSG:3857',
             'count': '5000', 'startIndex': str(start), 'sortBy': 'id'}
        code, body = http_get(f'{base}/geoserver/fgis/ows?' + urllib.parse.urlencode(q))
        if code != 200:
            sys.exit(f'GeoServer 回應 {code}：{body[:300]!r}')
        feats = json.loads(body)['features']
        for f in feats:
            p = f['properties']
            g = f.get('geometry') or {}
            if g.get('type') != 'Point':
                continue
            p['x'], p['y'] = g['coordinates'][:2]
            rows.append(p)
        print(f'  讀到 {len(rows):,} 筆', flush=True)
        if len(feats) < 5000:
            break
        start += 5000
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({'base': base, 'rows': rows}, ensure_ascii=False), encoding='utf-8')
    print(f'存到 {out}（{out.stat().st_size / 1e6:.1f} MB，{len(rows):,} 筆）')


# ---------------- 範圍與重要度 ----------------
def prepare(rows, early, late):
    """每筆加上 label、字數、圖示的最早／最晚級、名稱的最晚級、重要度排序鍵"""
    out = []
    for r in rows:
        mz, lz = r.get('min_zoom'), r.get('label_min_zoom')
        if mz is None:
            continue
        lz = lz if lz is not None else mz
        label = rl.label_of(r) or ''
        d = dict(r, label=label, chars=rl.char_count(label), width=rl.char_width(label), cur=(mz, lz),
                 maxz=r.get('max_zoom') or 99)
        if r.get('is_featured'):
            d['fixed'] = (mz, lz)
        else:
            top_tier = mz <= 14 and lz <= mz + 1           # 第一層：車站、大學、醫院、量販、百貨…（排法戊的 14/15）
            e = max(Z_MIN, mz - early)
            l_ = min(Z_MAX, mz + (0 if top_tier else late))
            d['icon_range'] = (min(e, l_), l_)
            d['label_late'] = min(Z_MAX, max(lz + late, l_))
        rg = d.get('icon_range', (0, 0))
        d['rank'] = (rg[0], rg[1], r.get('sort_key') if r.get('sort_key') is not None else 999, d['chars'], r['id'])
        out.append(d)
    out.sort(key=lambda d: (0 if 'fixed' in d else 1, d['rank']))
    return out


# ---------------- 三種排法 ----------------
def current(items):
    return {d['id']: d['cur'] for d in items}


def cell_of(d, z, px):
    size = px * res(z)
    return (math.floor((d['x'] + WORLD) / size), math.floor((WORLD - d['y']) / size))


def label_box(d, m, font, icon_px=16):
    """名稱框（公尺）：寬＝字寬×字級＋圖示寬，高＝字級＋4，置中在點上；m＝一個像素幾公尺"""
    w = (d['width'] * font + icon_px) * m / 2
    h = (font + 4) * m / 2
    return (d['x'] - w, d['y'] - h, d['x'] + w, d['y'] + h)


def grid(items, cell, q_icon, q_chars, font=None):
    icon_z, label_z = {}, {}
    for d in items:
        if 'fixed' in d:
            icon_z[d['id']], label_z[d['id']] = d['fixed']
    for z in ZOOMS:
        # 圖示
        used = Counter()
        for d in items:
            if d['id'] in icon_z and icon_z[d['id']] <= z:
                used[cell_of(d, z, cell)] += 1
        for d in items:                    # 到了最晚級：不管配額
            if d['id'] not in icon_z and d['icon_range'][1] <= z:
                icon_z[d['id']] = z
                used[cell_of(d, z, cell)] += 1
        for d in items:                    # items 已依重要度排好
            if d['id'] in icon_z or d['icon_range'][0] > z:
                continue
            c = cell_of(d, z, cell)
            if used[c] < q_icon:
                icon_z[d['id']] = z
                used[c] += 1
        # 名稱：圖示已出現的才標；font 有值時另外檢查名稱框不和已標的重疊（使用者 2026-11-17：同一格的名稱會疊在一起）
        chars = Counter()
        boxes = Hash(256 * res(z)) if font else None
        for d in items:
            if d['id'] in label_z and label_z[d['id']] <= z:
                chars[cell_of(d, z, cell)] += d['chars']
                if boxes is not None and d['chars']:
                    boxes.add(label_box(d, res(z), font))
        for d in items:
            if d['id'] in label_z or icon_z.get(d['id'], 99) > z:
                continue
            c = cell_of(d, z, cell)
            forced = d['label_late'] <= z
            fits = chars[c] + d['chars'] <= q_chars
            if fits and boxes is not None and d['chars']:
                fits = not boxes.hits(label_box(d, res(z), font))
            if forced or fits:
                label_z[d['id']] = z
                chars[c] += d['chars']
                if boxes is not None and d['chars']:
                    boxes.add(label_box(d, res(z), font))
    return {k: (icon_z[k], max(label_z.get(k, Z_MAX), icon_z[k])) for k in icon_z}


class Hash:
    """點或框的空間雜湊（公尺）"""

    def __init__(self, size):
        self.size, self.cells = size, defaultdict(list)

    def key(self, x, y):
        return (math.floor(x / self.size), math.floor(y / self.size))

    def add(self, box):
        x0, y0, x1, y1 = box
        for i in range(math.floor(x0 / self.size), math.floor(x1 / self.size) + 1):
            for j in range(math.floor(y0 / self.size), math.floor(y1 / self.size) + 1):
                self.cells[(i, j)].append(box)

    def hits(self, box):
        x0, y0, x1, y1 = box
        for i in range(math.floor(x0 / self.size), math.floor(x1 / self.size) + 1):
            for j in range(math.floor(y0 / self.size), math.floor(y1 / self.size) + 1):
                for b in self.cells.get((i, j), ()):
                    if b[0] < x1 and x0 < b[2] and b[1] < y1 and y0 < b[3]:
                        return True
        return False


def dist(items, radius, font, icon_px=16):
    icon_z, label_z = {}, {}
    for d in items:
        if 'fixed' in d:
            icon_z[d['id']], label_z[d['id']] = d['fixed']
    for z in ZOOMS:
        m = res(z)
        r = radius * m
        pts = Hash(r * 2)

        def circle(d):
            return (d['x'] - r / 2, d['y'] - r / 2, d['x'] + r / 2, d['y'] + r / 2)   # 兩點距離 < radius ⇔ 兩個邊長 radius 的方框重疊（近似）

        for d in items:
            if d['id'] in icon_z and icon_z[d['id']] <= z:
                pts.add(circle(d))
        for d in items:
            if d['id'] not in icon_z and d['icon_range'][1] <= z:
                icon_z[d['id']] = z
                pts.add(circle(d))
        for d in items:
            if d['id'] in icon_z or d['icon_range'][0] > z:
                continue
            b = circle(d)
            if not pts.hits(b):
                icon_z[d['id']] = z
                pts.add(b)
        # 名稱框：寬＝字寬×字級＋圖示寬，高＝字級＋4，置中在點上
        boxes = Hash(256 * m)

        def lbox(d):
            return label_box(d, m, font, icon_px)

        for d in items:
            if d['id'] in label_z and label_z[d['id']] <= z and d['chars']:
                boxes.add(lbox(d))
        for d in items:
            if d['id'] in label_z or icon_z.get(d['id'], 99) > z:
                continue
            if not d['chars']:
                label_z[d['id']] = z
                continue
            b = lbox(d)
            if d['label_late'] <= z or not boxes.hits(b):
                label_z[d['id']] = z
                boxes.add(b)
    return {k: (icon_z[k], max(label_z.get(k, Z_MAX), icon_z[k])) for k in icon_z}


# ---------------- 量測 ----------------
def tile_of(d, z):
    size = 2 * WORLD / 2 ** z
    return (math.floor((d['x'] + WORLD) / size), math.floor((WORLD - d['y']) / size))


def per_tile(items, zl):
    """{z: {tile: [圖示, 字數]}}"""
    out = {z: defaultdict(lambda: [0, 0]) for z in ZOOMS}
    for d in items:
        iz, lz = zl[d['id']]
        for z in ZOOMS:
            if iz <= z <= d['maxz']:
                t = out[z][tile_of(d, z)]
                t[0] += 1
                if lz <= z:
                    t[1] += d['chars']
    return out


def in_window(tile, z, window):
    wz, wx, wy = window
    if z < wz:
        return False
    k = 2 ** (z - wz)
    return tile[0] // k == wx and tile[1] // k == wy


def window_load(pt, window):
    res_ = {}
    for z in ZOOMS:
        if z < window[0]:
            continue
        n = 4 ** (z - window[0])
        tiles = [v for t, v in pt[z].items() if in_window(t, z, window)]
        res_[z] = (sum(a + b for a, b in tiles) / n, sum(a for a, _ in tiles) / n)
    return res_


def quantile(xs, q):
    if not xs:
        return 0
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(q * len(xs)))]


def spread(pt, items):
    """全試作區：以 z17 有地標的位置為準，各級每張圖磚負載的分布（含 0）"""
    out = {}
    for z in ZOOMS:
        if z < 14:
            continue
        occupied = {tile_of(d, z) for d in items}
        loads = [sum(pt[z].get(t, (0, 0))) for t in occupied]
        out[z] = {'tiles': len(occupied), 'p10': quantile(loads, 0.10), 'p50': quantile(loads, 0.5),
                  'p90': quantile(loads, 0.9), 'max': max(loads), 'empty': sum(1 for v in loads if v == 0) / len(loads)}
    return out


def check(items, zl):
    bad = [d['id'] for d in items if zl[d['id']][1] < zl[d['id']][0]]
    miss = [d['id'] for d in items if d['id'] not in zl]
    out_range = [d['id'] for d in items if 'icon_range' in d and not (d['icon_range'][0] <= zl[d['id']][0] <= d['icon_range'][1])]
    return bad, miss, out_range


def render(path, items, results, zooms, size=480):
    """畫面比較：每塊範圍的中心、每一級一格（size×size 實際像素），點＋名稱（全部畫出來、不避讓，看得出擠不擠）"""
    from html import escape
    zs = [int(z) for z in zooms.split(',')]
    parts = ['<!doctype html><meta charset="utf-8"><title>出現級模擬</title>',
             '<style>body{font-family:sans-serif;background:#fff;color:#222;margin:16px}'
             'table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:4px;vertical-align:top}'
             'svg{background:#f6f6f2;display:block}</style>',
             f'<p>每格是畫面上實際 {size}×{size} 像素（範圍中心），名稱 12 px 全部畫出、不避讓；橘點＝重要地標。</p>']
    for wname, (wz, wx, wy) in WINDOWS.items():
        cx = -WORLD + (wx + 0.5) * 2 * WORLD / 2 ** wz
        cy = WORLD - (wy + 0.5) * 2 * WORLD / 2 ** wz
        parts.append(f'<h2>{escape(wname)}</h2><table><tr><th></th>' + ''.join(f'<th>z{z}</th>' for z in zs) + '</tr>')
        for name, zl, _ in results:
            parts.append(f'<tr><th>{escape(name)}</th>')
            for z in zs:
                m = res(z)
                svg = [f'<svg width="{size}" height="{size}" viewBox="0 0 {size} {size}">']
                n = 0
                for d in items:
                    iz, lz = zl[d['id']]
                    if not (iz <= z <= d['maxz']):
                        continue
                    px = (d['x'] - cx) / m + size / 2
                    py = (cy - d['y']) / m + size / 2
                    if not (-100 < px < size + 100 and -20 < py < size + 20):
                        continue
                    n += 1
                    color = '#d9480f' if 'fixed' in d else '#1c7ed6'
                    svg.append(f'<circle cx="{px:.1f}" cy="{py:.1f}" r="3.5" fill="{color}"/>')
                    if lz <= z and d['label']:
                        svg.append(f'<text x="{px + 6:.1f}" y="{py + 4:.1f}" font-size="12">{escape(d["label"])}</text>')
                svg.append(f'<text x="4" y="{size - 6}" font-size="11" fill="#666">{n} 個圖示</text></svg>')
                parts.append('<td>' + ''.join(svg) + '</td>')
            parts.append('</tr>')
        parts.append('</table>')
    Path(path).write_text('\n'.join(parts), encoding='utf-8')
    print(f'\n畫面比較存到 {path}')


def run(args):
    sys.stdout.reconfigure(errors='replace')
    data = json.loads(Path(args.data).read_text(encoding='utf-8'))
    items = prepare(data['rows'], args.early, args.late)
    n_fixed = sum(1 for d in items if 'fixed' in d)
    print(f'資料：地標點 {len(items):,} 筆（重要地標 {n_fixed}）；範圍：最早＝現行−{args.early}、最晚＝現行＋{args.late}（第一層最晚＝現行）')
    rng = Counter((d['cur'][0], d['icon_range']) for d in items if 'icon_range' in d)
    print('現行出現級 → 圖示範圍：' + '、'.join(f'z{c}→{r[0]}～{r[1]} {n:,} 筆' for (c, r), n in sorted(rng.items())))

    variants = [('現行（排法戊）', current(items))]
    for g in args.grid or ['128:4:24']:
        c, qi, qc, *f = (int(v) for v in g.split(':'))
        font = f[0] if f else None
        variants.append((f'格子 {c}px：圖示 {qi}、字數 {qc}' + (f'、名稱不重疊（字級 {font}px）' if font else ''),
                         grid(items, c, qi, qc, font)))
    for s in args.dist or ['40:12']:
        r, f = (int(v) for v in s.split(':'))
        variants.append((f'距離 {r}px、字級 {f}px', dist(items, r, f)))

    zs = [z for z in ZOOMS if z >= 14]
    results = []
    for name, zl in variants:
        bad, miss, out_range = check(items, zl)
        if bad or miss or out_range:
            print(f'!! {name}：名稱早於圖示 {len(bad)}、沒有級數 {len(miss)}、超出範圍 {len(out_range)}')
        pt = per_tile(items, zl)
        results.append((name, zl, pt))

    for wname, window in WINDOWS.items():
        print(f'\n## {wname} {"/".join(map(str, window))}：每張 256 px 圖磚的負載（圖示＋字數）；括號內為圖示數')
        print('| 排法 | ' + ' | '.join(f'z{z}' for z in zs) + ' |')
        print('|---|' + '---|' * len(zs))
        for name, _, pt in results:
            w = window_load(pt, window)
            print(f'| {name} | ' + ' | '.join(f'{w[z][0]:.1f}（{w[z][1]:.1f}）' for z in zs) + ' |')

    print('\n## 三塊範圍同一級的差距（市中心÷低密度的負載）')
    print('| 排法 | ' + ' | '.join(f'z{z}' for z in zs) + ' |')
    print('|---|' + '---|' * len(zs))
    for name, _, pt in results:
        a, b = window_load(pt, WINDOWS['市中心']), window_load(pt, WINDOWS['低密度'])
        print(f'| {name} | ' + ' | '.join((f'{a[z][0] / b[z][0]:.1f} 倍' if b[z][0] else '—') for z in zs) + ' |')

    print('\n## 全試作區：有地標的圖磚（以 z17 有地標的位置為準）每張負載的分布；空＝負載 0 的比例')
    print('| 排法 | z | 圖磚數 | p10 | 中位數 | p90 | 最大 | 空 |')
    print('|---|---|---|---|---|---|---|---|')
    for name, _, pt in results:
        for z, s in spread(pt, items).items():
            print(f"| {name} | {z} | {s['tiles']:,} | {s['p10']} | {s['p50']} | {s['p90']} | {s['max']} | {s['empty']:.0%} |")

    print('\n## 圖示的出現級（筆數）')
    print('| 排法 | ' + ' | '.join(f'z{z}' for z in ZOOMS) + ' |')
    print('|---|' + '---|' * len(ZOOMS))
    for name, zl, _ in results:
        c = Counter(v[0] for v in zl.values())
        print(f'| {name} | ' + ' | '.join(f'{c.get(z, 0):,}' for z in ZOOMS) + ' |')

    if args.perturb:
        # 改一筆的影響範圍：隨機拿掉一筆（＝歇業）重算，數有幾筆的級數變了、最遠的離它多遠（z14 的像素）
        import random
        cands = [d for d in items if 'fixed' not in d]
        print(f'\n## 改一筆的影響：從 z16 以前就出現的隨機拿掉 {args.perturb} 筆（seed={args.seed}）重算；變動筆數與最遠距離（z14 像素，1 px ≈ 9.6 m）')
        print('| 排法 | 變動筆數 中位數 | 最多 | 最遠距離 中位數 | 最遠 |')
        print('|---|---|---|---|---|')
        algos = [(n, f) for n, f in zip([v[0] for v in variants[1:]],
                                         [('grid', g) for g in (args.grid or ['128:4:24'])] + [('dist', s) for s in (args.dist or ['40:12'])])]
        for (name, (kind, spec)), (_, zl, _) in zip(algos, results[1:]):
            counts, far = [], []
            # 只挑這個排法下 z16 以前就出現的（z17 才出現的拿掉不影響別人，中位數會一直是 0）
            early_ones = [d for d in cands if zl[d['id']][0] < Z_MAX]
            for p in random.Random(args.seed).sample(early_ones, min(args.perturb, len(early_ones))):
                rest = [d for d in items if d['id'] != p['id']]
                v = [int(x) for x in spec.split(':')]
                zl2 = grid(rest, v[0], v[1], v[2], v[3] if len(v) > 3 else None) if kind == 'grid' else dist(rest, v[0], v[1])
                diff = [d for d in rest if zl2[d['id']] != zl[d['id']]]
                counts.append(len(diff))
                far.append(max((math.hypot(d['x'] - p['x'], d['y'] - p['y']) / res(14) for d in diff), default=0))
            print(f'| {name} | {quantile(counts, 0.5)} | {max(counts)} | {quantile(far, 0.5):.0f} | {max(far):.0f} |')

    if args.html:
        render(args.html, items, results, args.html_zooms)

    if args.json:
        Path(args.json).write_text(json.dumps({n: {str(k): v for k, v in zl.items()} for n, zl, _ in results}, ensure_ascii=False),
                                   encoding='utf-8')


def verify(args):
    """資料庫（migration 0093 的 core.density_compute）與這支的算法逐筆比對：用資料庫匯出的輸入重算，比對每筆的圖示級、名稱級。
    另外比對字數、字寬（資料庫的 core.label_chars、core.label_width 與這支的 char_count、char_width）。
    CSV 欄位（tools/check/density_export.sql 匯出）：id,x,y,label,chars,width,fixed_icon,fixed_label,early,late,label_late,sort_key,
    g_icon,g_label,d_icon,d_label（g＝格子配額、d＝排擠距離；沒有的算法留空）"""
    import csv
    sys.stdout.reconfigure(errors='replace')
    with open(args.csv, encoding='utf-8', newline='') as f:
        rows = list(csv.DictReader(f))
    num = lambda v: None if v in ('', None) else int(v)
    items, db = [], {'g': {}, 'd': {}}
    bad_text = []
    for r in rows:
        i = int(r['id'])
        label = r['label'] or ''
        d = {'id': i, 'x': float(r['x']), 'y': float(r['y']), 'label': label, 'chars': int(r['chars']),
             'width': float(r['width']), 'maxz': 99}
        if rl.char_count(label) != d['chars'] or rl.char_width(label) != d['width']:
            bad_text.append((i, label, d['chars'], rl.char_count(label), d['width'], rl.char_width(label)))
        if r['early'] in ('', None):
            d['fixed'] = (num(r['fixed_icon']), num(r['fixed_label']))
            d['rank'] = (0,)
        else:
            d['icon_range'] = (num(r['early']), num(r['late']))
            d['label_late'] = num(r['label_late'])
            d['rank'] = (num(r['early']), num(r['late']), num(r['sort_key']), d['chars'], i)
            for k in ('g', 'd'):
                if r.get(f'{k}_icon') not in ('', None):
                    db[k][i] = (num(r[f'{k}_icon']), num(r[f'{k}_label']))
        items.append(d)
    items.sort(key=lambda d: (0 if 'fixed' in d else 1, d['rank']))
    n_fixed = sum(1 for d in items if 'fixed' in d)
    print(f'資料庫匯出：{len(items):,} 筆（固定的 {n_fixed:,}）')
    print(f'字數、字寬與 Python 不同：{len(bad_text)} 筆' + ('' if not bad_text else '，例如 ' + '；'.join(
        f'#{i}「{t}」字數 {a}／{b}、字寬 {c}／{e}' for i, t, a, b, c, e in bad_text[:5])))
    ok = not bad_text
    for k, name, spec in (('g', '格子配額', args.grid), ('d', '排擠距離', args.dist)):
        if not db[k]:
            print(f'{name}：CSV 沒有結果，略過')
            continue
        v = [int(x) for x in spec.split(':')]
        zl = grid(items, v[0], v[1], v[2], v[3] if len(v) > 3 and v[3] else None) if k == 'g' else dist(items, v[0], v[1])
        diff = [(i, db[k][i], zl.get(i)) for i in db[k] if zl.get(i) != db[k][i]]
        extra = [i for i in zl if i not in db[k] and not any(d['id'] == i and 'fixed' in d for d in items[:n_fixed])]
        print(f'{name}（{spec}）：比對 {len(db[k]):,} 筆，不同 {len(diff)} 筆、資料庫少了 {len(extra)} 筆'
              + ('' if not diff else '，例如 ' + '；'.join(f'#{i} 資料庫 {a}／Python {b}' for i, a, b in diff[:10])))
        ok = ok and not diff and not extra
    print('結果：' + ('完全相同' if ok else '有差異'))
    sys.exit(0 if ok else 1)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)
    a = sub.add_parser('dump')
    a.add_argument('--base', required=True)
    a.add_argument('--out', required=True)
    b = sub.add_parser('run')
    b.add_argument('--data', required=True)
    b.add_argument('--grid', action='append', metavar='格子px:圖示:字數[:字級px]', help='格子配額的參數，可重複；加字級＝名稱框也不重疊')
    b.add_argument('--dist', action='append', metavar='距離px:字級px', help='排擠距離的參數，可重複')
    b.add_argument('--early', type=int, default=2, help='最早級＝現行−early（預設 2）')
    b.add_argument('--late', type=int, default=1, help='最晚級＝現行＋late（預設 1；第一層不延後）')
    b.add_argument('--json', help='另存每筆的級數')
    b.add_argument('--perturb', type=int, default=0, help='量「改一筆的影響」：隨機拿掉幾筆各重算一次')
    b.add_argument('--seed', type=int, default=1)
    b.add_argument('--html', help='另存畫面比較（HTML＋SVG）')
    b.add_argument('--html-zooms', default='14,15,16', help='畫面比較要畫哪幾級（逗號分隔）')
    c = sub.add_parser('verify', help='資料庫的算法與這支逐筆比對（CSV 由 tools/check/density_export.sql 匯出）')
    c.add_argument('--csv', required=True)
    c.add_argument('--grid', default='256:10:48:12', help='資料庫用的格子配額參數（格子px:圖示:字數:字級px）')
    c.add_argument('--dist', default='56:12', help='資料庫用的排擠距離參數（距離px:字級px）')
    args = ap.parse_args()
    {'dump': dump, 'run': run, 'verify': verify}[args.cmd](args)


if __name__ == '__main__':
    main()
