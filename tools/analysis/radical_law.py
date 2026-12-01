"""開方根定律（Töpfer & Pillewizer 1966）檢驗：各縮放等級保留的地標與畫面負載 vs 定律估算（決策紀錄第 12 條、試作分析紀錄 A08）。

定律：n_f = n_a × √(M_a / M_f)。M 是比例尺分母；網頁地圖每縮小一級，分母變 2 倍，
所以從基準級 z_a 往小比例尺 z_f：n_f = n_a × 2^(-(z_a - z_f)/2)。基準取 z17（一般店家從這級出現，全部地標都在）。

畫面負載（2026-10-08 使用者提出：名稱有字數，三個字就算三點，才反映畫面擁擠程度）：
  負載 ＝ 地標圖示數 ＋ 名稱字數（地標名稱＋建物名稱；不計空白）
  另列「字寬負載」：全形字（中文）算 1、半形字（英數）算 0.5——「7-ELEVEN」8 個字，約佔 4 個中文字寬。
  建物面本身是底色，不算圖示；建物名稱（z17 起）的字要算。

兩種量法：
  1. 全試作區（規則層級）：GeoServer WFS 取全部地標、全部有名稱的建物的出現級、名稱級與名稱，
     依規則算「該級會出現／標名稱」與字數（名稱用 label_field：short 時用簡稱）。
  2. 最密集的實際畫面：臺中車站一帶固定範圍（z14 圖磚 13684/7059 的範圍，約 2.4 km 見方），
     從 Martin 取各級涵蓋這塊範圍的圖磚，解碼後依座標只數範圍內的圖徵（同一 id 只數一次；建物取第一個頂點判斷）。
     這是圖磚裡實際送出的數量；前端避讓（declutter）之後畫面上的名稱會更少，這裡不含。

用法（Windows 開發機，經 nginx，唯讀）：
  .venv\\Scripts\\python tools\\analysis\\radical_law.py --base http://<NAS>:8088 [--json out.json]
只用標準函式庫。
"""
import argparse
import json
import sys
import unicodedata
import urllib.parse
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'check'))
from martin_geoserver import _fields, _varint, decode_mvt, http_get  # noqa: E402

WORLD = 20037508.342789244
BASE_Z = 17
WINDOW = (14, 13684, 7059)       # 臺中車站一帶
ZOOMS = range(11, 18)


# ---------------- 字數 ----------------
def char_count(text):
    """名稱的字數（不計空白）"""
    return sum(1 for c in text if not c.isspace()) if text else 0


def char_width(text):
    """以中文字寬為 1：全形（W、F）算 1，其餘（英數、半形符號）算 0.5，空白不計"""
    if not text:
        return 0.0
    return sum(1.0 if unicodedata.east_asian_width(c) in ('W', 'F') else 0.5 for c in text if not c.isspace())


def empty_stats():
    return {'icons': 0, 'lm_labels': 0, 'bld_labels': 0, 'chars': 0, 'width': 0.0, 'featured': 0}


def add_label(st, text, kind):
    if not text:
        return
    st['lm_labels' if kind == 'lm' else 'bld_labels'] += 1
    st['chars'] += char_count(text)
    st['width'] += char_width(text)


def load(st):
    return st['icons'] + st['chars']


def load_w(st):
    return st['icons'] + st['width']


# ---------------- 圖磚 ----------------
def tile_bounds(z, x, y):
    size = 2 * WORLD / 2 ** z
    minx = -WORLD + x * size
    maxy = WORLD - y * size
    return minx, maxy - size, minx + size, maxy


def decode_first_vertex(data, layer, z, x, y):
    """回傳 [(id, props, (mx, my))]；取每個圖徵幾何的第一個頂點（點就是點本身），換成 EPSG:3857 公尺"""
    minx, miny, maxx, maxy = tile_bounds(z, x, y)
    props_rows = {r['id']: r['props'] for r in decode_mvt(data).get(layer, [])}
    out = []
    for f, _, lay in _fields(data):
        if f != 3:
            continue
        name, extent, feats = None, 4096, []
        for lf, _, lv in _fields(lay):
            if lf == 1:
                name = lv.decode('utf-8')
            elif lf == 5:
                extent = lv
            elif lf == 2:
                feats.append(lv)
        if name != layer:
            continue
        for fb in feats:
            fid, px = None, None
            for ff, _, fv in _fields(fb):
                if ff == 1:
                    fid = fv
                elif ff == 4:   # geometry：第一個指令是 MoveTo(1)，後接 zigzag 的 dx、dy
                    cmd, j = _varint(fv, 0)
                    if cmd & 7 == 1:
                        dx, j = _varint(fv, j)
                        dy, j = _varint(fv, j)
                        px = ((dx >> 1) ^ -(dx & 1), (dy >> 1) ^ -(dy & 1))
            if px is None:
                continue
            mx = minx + px[0] / extent * (maxx - minx)
            my = maxy - px[1] / extent * (maxy - miny)
            out.append((fid, props_rows.get(fid, {}), (mx, my)))
    return out


def window_tiles(z):
    wz, wx, wy = WINDOW
    if z >= wz:
        k = 2 ** (z - wz)
        return [(z, wx * k + i, wy * k + j) for i in range(k) for j in range(k)]
    k = 2 ** (wz - z)
    return [(z, wx // k, wy // k)]


def window_counts(base):
    wminx, wminy, wmaxx, wmaxy = tile_bounds(*WINDOW)
    res = {}
    for z in ZOOMS:
        tiles = window_tiles(z)
        seen = {'landmark_point': {}, 'building': {}}
        for layer, fn in (('landmark_point', 'tile_landmark_point'), ('building', 'tile_building')):
            for tz, tx, ty in tiles:
                code, data = http_get(f'{base}/tiles/{fn}/{tz}/{tx}/{ty}')
                if code == 200 and data:
                    for fid, props, (mx, my) in decode_first_vertex(data, layer, tz, tx, ty):
                        if wminx <= mx < wmaxx and wminy <= my < wmaxy:
                            seen[layer][fid] = props
                elif code not in (200, 204):
                    sys.exit(f'Martin 回應 {code}：{fn}/{tz}/{tx}/{ty}')
        st = empty_stats()
        for p in seen['landmark_point'].values():
            st['icons'] += 1
            st['featured'] += 1 if p.get('is_featured') else 0
            add_label(st, p.get('label'), 'lm')
        for p in seen['building'].values():
            add_label(st, p.get('label'), 'bld')
        st['tiles'] = len(tiles) if z >= WINDOW[0] else None
        res[z] = st
    return res


# ---------------- 全試作區（WFS） ----------------
def wfs_all(base, layer, props, cql=None):
    rows, start = [], 0
    while True:
        q = {'service': 'WFS', 'version': '2.0.0', 'request': 'GetFeature', 'typeNames': f'fgis:{layer}',
             'outputFormat': 'application/json', 'propertyName': ','.join(props),
             'count': '5000', 'startIndex': str(start), 'sortBy': 'id'}
        if cql:
            q['CQL_FILTER'] = cql
        code, body = http_get(f'{base}/geoserver/fgis/ows?' + urllib.parse.urlencode(q))
        if code != 200:
            sys.exit(f'GeoServer 回應 {code}：{body[:300]!r}')
        feats = json.loads(body)['features']
        rows += [f['properties'] for f in feats]
        if len(feats) < 5000:
            return rows
        start += 5000


def label_of(r):
    if r.get('label_field') == 'short' and r.get('short_name'):
        return r['short_name']
    return r.get('name')


def shown(r, z):
    return r.get('min_zoom') is not None and r['min_zoom'] <= z <= (r.get('max_zoom') or 99)


def region_counts(lms, blds):
    res = {}
    for z in ZOOMS:
        st = empty_stats()
        for r in lms:
            if shown(r, z):
                st['icons'] += 1
                st['featured'] += 1 if r.get('is_featured') else 0
                if (r.get('label_min_zoom') or 0) <= z:
                    add_label(st, label_of(r), 'lm')
        for r in blds:
            # 有地標點的建物由點標名稱，建物面不標（決策第 8 條補充；tile_building 的規則）
            if shown(r, z) and not r.get('has_landmark_point') and (r.get('label_min_zoom') or 0) <= z:
                add_label(st, label_of(r), 'bld')
        st['tiles'] = None
        res[z] = st
    return res


# ---------------- 輸出 ----------------
def law(n_base, z):
    return n_base * 2 ** (-(BASE_Z - z) / 2)


def print_tables(title, data, per_tile):
    b = data[BASE_Z]
    print(f'\n## {title}（基準 z{BASE_Z}：圖示 {b["icons"]:,}、名稱 {b["lm_labels"] + b["bld_labels"]:,}、'
          f'字數 {b["chars"]:,}、負載 {load(b):,}）')
    head = '| z | 圖示 | 地標名稱 | 建物名稱 | 字數 | 負載（圖示＋字數） | 定律估算 | 實際／估算 | 字寬負載 |'
    sep = '|---|---|---|---|---|---|---|---|---|'
    if per_tile:
        head += ' 圖磚數 | 每張圖磚：圖示 | 每張圖磚：負載 |'
        sep += '---|---|---|'
    print(head)
    print(sep)
    for z in ZOOMS:
        d = data[z]
        est = law(load(b), z)
        line = (f"| {z} | {d['icons']:,} | {d['lm_labels']:,} | {d['bld_labels']:,} | {d['chars']:,} | {load(d):,} | "
                f"{est:,.0f} | {load(d) / est:.2f} | {load_w(d):,.0f} |")
        if per_tile:
            if d['tiles']:
                line += f" {d['tiles']} | {d['icons'] / d['tiles']:.1f} | {load(d) / d['tiles']:.1f} |"
            else:
                line += ' （1 張的一部分） | — | — |'
        print(line)


def main():
    sys.stdout.reconfigure(errors='replace')
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--base', required=True)
    ap.add_argument('--json', help='另存原始數字（JSON）')
    args = ap.parse_args()
    base = args.base.rstrip('/')

    lms = wfs_all(base, 'landmark_point',
                  ['id', 'name', 'short_name', 'label_field', 'type_code', 'min_zoom', 'max_zoom', 'label_min_zoom', 'is_featured'])
    blds = wfs_all(base, 'building',
                   ['id', 'name', 'short_name', 'label_field', 'min_zoom', 'max_zoom', 'label_min_zoom', 'has_landmark_point'],
                   cql='name IS NOT NULL')
    print(f'全試作區：地標點 {len(lms):,} 筆、有名稱的建物 {len(blds):,} 筆（GeoServer WFS）')
    names = [label_of(r) for r in lms if label_of(r)]
    print(f'地標名稱平均 {sum(map(char_count, names)) / len(names):.2f} 字、字寬 {sum(map(char_width, names)) / len(names):.2f}')

    region = region_counts(lms, blds)
    win = window_counts(base)
    print_tables('全試作區（規則層級）', region, per_tile=False)
    print_tables('臺中車站一帶 2.4 km 見方（圖磚實際送出）', win, per_tile=True)

    print('\n## 全試作區：各分類最早出現的級數')
    first = {}
    for r in lms:
        first.setdefault(r['type_code'], Counter())[r['min_zoom']] += 1
    for t in sorted(first, key=lambda t: -sum(first[t].values()))[:15]:
        print(f'- {t}：' + '、'.join(f'z{mz} {n:,}' for mz, n in sorted(first[t].items())))

    if args.json:
        Path(args.json).write_text(json.dumps({'region': region, 'window': win}, ensure_ascii=False, indent=1), encoding='utf-8')


if __name__ == '__main__':
    main()
