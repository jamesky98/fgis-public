"""Martin ↔ GeoServer 一致性驗收（唯讀；CLAUDE.md 第一節）。

「地圖看得到、點了查不到」在畫面上跟「本來就沒資料」一模一樣，人工點不出來，所以用腳本抽查：
從 Martin 圖磚取出圖徵（feature id 與屬性），逐一向 GeoServer WFS 以同一個 id 查詢，檢查
  1. 查得到，而且 GeoServer 的 feature id 是固定的 <圖層>.<id>（pub.gt_pk_metadata 有生效）
  2. 兩邊共有的屬性相同；圖磚的 label 等於 GeoServer 的 name 或 short_name
  3. GeoServer 回傳的幾何落在該圖磚範圍內（含 64/4096 外擴）

結果分三種：通過／失敗／無法驗證（圖磚全空時無法驗證，不算通過）。有失敗時結束碼 1。

用法（Windows 開發機，經 nginx）：
  .venv\\Scripts\\python tools\\check\\martin_geoserver.py --base http://<NAS>:8088 [--sample 30] [--seed 1]
GeoServer 的資料服務要登入（決策紀錄第 15 條）：先設環境變數 FGIS_USER、FGIS_PASSWORD（檢視者帳號即可）；
只設 FGIS_USER 時會在終端機問密碼；兩個都沒設時，在終端機依序問帳號與密碼（密碼不顯示）。

只用標準函式庫；MVT 以最小的 protobuf 解碼讀取。
"""
import argparse
import getpass
import http.cookiejar
import json
import math
import os
import random
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

WS = 'fgis'
# 臺中車站一帶（120.6869°E, 24.1373°N；試作分析紀錄 A04、A05 的已知圖磚），每層取中心圖磚與周圍 8 張
LAYERS = {
    # 圖層：(圖磚函式, zoom, 中心 x, 中心 y, 比對的共有屬性)
    # 建物取 z17：名稱 z17 起才標（STR.BLD label_min_zoom），z16 抽不到 label，標註比對會形同虛設
    'building':       ('tile_building', 17, 109477, 56474,
                       ['type_code', 'house_type', 'structure', 'floors_above', 'z_order', 'style_key']),
    'landmark_point': ('tile_landmark_point', 17, 109477, 56474,
                       ['type_code', 'sort_key', 'style_key', 'is_derived', 'is_featured']),
    'landmark_area':  ('tile_landmark_area', 15, 27369, 14118,
                       ['type_code', 'role', 'z_order', 'style_key']),
    # 交通、水系（0032；2026-10-17 匯入）：線的名稱沿線標（交通 z15、水系 z13 起帶 label）；面不標
    'transport_line': ('tile_transport_line', 15, 27369, 14118,
                       ['type_code', 'z_order', 'sort_key', 'style_key', 'level']),
    'transport_area': ('tile_transport_area', 16, 54738, 28237,
                       ['type_code', 'z_order', 'style_key', 'level', 'name']),   # 0090：面的圖磚帶 name（點選、重疊清單用；不標字）
    'water_line':     ('tile_water_line', 13, 6842, 3529,
                       ['type_code', 'z_order', 'sort_key', 'style_key']),
    'water_area':     ('tile_water_area', 14, 13684, 7059,
                       ['type_code', 'z_order', 'style_key', 'name']),
    # 單線（0049，決策紀錄第 23 條）：標為形狀的中心線；不帶名稱。交通取臺中車站一帶（有臺鐵），水系取水系面同一張
    'transport_single': ('tile_transport_single', 13, 6842, 3529,
                         ['type_code', 'z_order', 'style_key', 'level']),
    'water_single':     ('tile_water_single', 14, 13684, 7059,
                         ['type_code', 'z_order', 'style_key']),
    # 後台新增的圖層（0072，決策紀錄第 33 條）：一個圖磚來源裡每個圖層一個 MVT 圖層（名稱＝圖層代碼），GeoServer 只有 extra_feature。
    # 臺中車站一帶 z15 有村里界（界線指定給圖層之後）；面的名稱另外送一個點（label_only），一樣以 id、geom_id 對回去
    'extra_feature':  ('tile_extra', 15, 27369, 14118,
                       ['type_code', 'z_order', 'sort_key', 'style_key']),
}
# 圖磚應帶名稱標註的圖層（landmark_area 依決策第 8 條補充不標；交通、水系的面不標）
LABELED = ('building', 'landmark_point', 'transport_line', 'water_line', 'extra_feature')
# 主鍵 (id, geom_id) 的圖層：一個圖徵可以有多段幾何，MVT 的 feature id 放不下兩個欄位，id、geom_id 放在屬性
COMPOSITE = ('landmark_area', 'transport_line', 'transport_area', 'water_line', 'water_area', 'transport_single', 'water_single', 'extra_feature')
# MVT 圖層名與 GeoServer 圖層名不同的：收圖磚裡的全部 MVT 圖層，MVT 圖層名要等於 GeoServer 的 layer 欄位
MULTI_MVT = ('extra_feature',)
EXTENT = 4096
BUFFER = 64
WORLD = 20037508.342789244


# ---------------- MVT 解碼 ----------------
def _varint(b, i):
    r = s = 0
    while True:
        c = b[i]
        i += 1
        r |= (c & 0x7F) << s
        s += 7
        if c < 0x80:
            return r, i


def _fields(b):
    i = 0
    while i < len(b):
        k, i = _varint(b, i)
        f, w = k >> 3, k & 7
        if w == 0:
            v, i = _varint(b, i)
        elif w == 2:
            n, i = _varint(b, i)
            v = b[i:i + n]
            i += n
        elif w == 1:
            v = b[i:i + 8]
            i += 8
        elif w == 5:
            v = b[i:i + 4]
            i += 4
        else:
            raise ValueError(f'不支援的 wire type {w}')
        yield f, w, v


def _value(b):
    import struct
    for f, w, v in _fields(b):
        if f == 1:
            return v.decode('utf-8')
        if f == 2:
            return struct.unpack('<f', v)[0]
        if f == 3:
            return struct.unpack('<d', v)[0]
        if f in (4, 5):
            return v if v < 2 ** 63 else v - 2 ** 64
        if f == 6:
            return (v >> 1) ^ -(v & 1)
        if f == 7:
            return bool(v)
    return None


def decode_mvt(data):
    """回傳 {圖層名: [ {'id': int|None, 'props': {...}} ]}"""
    out = {}
    for f, _, layer in _fields(data):
        if f != 3:
            continue
        name, keys, values, feats = None, [], [], []
        for lf, _, lv in _fields(layer):
            if lf == 1:
                name = lv.decode('utf-8')
            elif lf == 3:
                keys.append(lv.decode('utf-8'))
            elif lf == 4:
                values.append(_value(lv))
            elif lf == 2:
                feats.append(lv)
        rows = []
        for fb in feats:
            fid, tags = None, []
            for ff, fw, fv in _fields(fb):
                if ff == 1:
                    fid = fv
                elif ff == 2:
                    j = 0
                    while j < len(fv):
                        t, j = _varint(fv, j)
                        tags.append(t)
            props = {keys[tags[k]]: values[tags[k + 1]] for k in range(0, len(tags), 2)}
            rows.append({'id': fid, 'props': props})
        out[name] = rows
    return out


# ---------------- HTTP ----------------
# GeoServer 的資料服務要登入（決策紀錄第 13、15 條）：登入後的 session cookie 由這個 opener 帶著
_COOKIES = http.cookiejar.CookieJar()
_OPENER = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(_COOKIES))


def http_get(url):
    req = urllib.request.Request(url, headers={'Accept-Encoding': 'identity', 'Cache-Control': 'no-cache'})
    try:
        with _OPENER.open(req, timeout=60) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def login(base, username, password):
    """以帳號登入後端（/api/auth/login），session cookie 存進 _OPENER；失敗就結束"""
    body = json.dumps({'username': username, 'password': password}).encode('utf-8')
    req = urllib.request.Request(f'{base}/api/auth/login', data=body, headers={'Content-Type': 'application/json'})
    try:
        with _OPENER.open(req, timeout=30) as r:
            user = json.loads(r.read())['user']
    except urllib.error.HTTPError as e:
        sys.exit(f'登入失敗（{e.code}）：{e.read()[:200].decode("utf-8", "replace")}')
    if user.get('mustChangePassword'):
        sys.exit(f'帳號 {username} 還沒改過臨時密碼，先在網頁登入改密碼')
    return user


def tile_bounds_3857(z, x, y):
    size = 2 * WORLD / 2 ** z
    m = size * BUFFER / EXTENT
    minx = -WORLD + x * size
    maxy = WORLD - y * size
    return minx - m, maxy - size - m, minx + size + m, maxy + m


def geom_bbox(g):
    xs, ys = [], []

    def walk(c):
        if isinstance(c[0], (int, float)):
            xs.append(c[0])
            ys.append(c[1])
        else:
            for cc in c:
                walk(cc)
    walk(g['coordinates'])
    return min(xs), min(ys), max(xs), max(ys)


def same(a, b):
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool):
        return math.isclose(float(a), float(b), rel_tol=1e-6, abs_tol=1e-6)
    return a == b


def wfs_get(base, layer, flt):
    q = {
        'service': 'WFS', 'version': '2.0.0', 'request': 'GetFeature',
        'typeNames': f'{WS}:{layer}', 'outputFormat': 'application/json', 'srsName': 'EPSG:3857',
    }
    q.update(flt)
    code, body = http_get(f'{base}/geoserver/{WS}/ows?' + urllib.parse.urlencode(q))
    if code != 200:
        text = body.decode('utf-8', 'replace')
        m = re.search(r'<ows:ExceptionText>(.*?)</ows:ExceptionText>', text, re.S)
        return code, None, (m.group(1).strip() if m else text[:300])
    try:
        return code, json.loads(body), None
    except ValueError:
        return code, None, body[:300].decode('utf-8', 'replace')


# ---------------- 檢查 ----------------
def check_layer(base, layer, sample, rng):
    fn, z, cx, cy, attrs = LAYERS[layer]
    feats = []   # (z, x, y, row)
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            x, y = cx + dx, cy + dy
            code, data = http_get(f'{base}/tiles/{fn}/{z}/{x}/{y}')
            if code == 200 and data:
                mvt = decode_mvt(data)
                for name in (mvt if layer in MULTI_MVT else [layer]):
                    for row in mvt.get(name, []):
                        row['mvt'] = name
                        feats.append((z, x, y, row))
            elif code not in (200, 204):
                return 'fail', f'Martin {fn}/{z}/{x}/{y} 回應 {code}', [], None
    if not feats:
        return 'skip', f'臺中車站一帶 9 張 z{z} 圖磚都沒有圖徵（資料未匯入或圖層壞掉，無法區分）', [], None

    # 分層抽樣：帶 label 的圖徵先抽（最多一半），其餘隨機。有名稱的建物很少，純隨機抽 30 個常常一個都沒有，
    # 標註比對就形同虛設（實測 seed=20261008：建物 z17 圖磚 1,772 個圖徵，隨機 30 個帶 label 的 0 個）
    labeled = [i for i, f in enumerate(feats) if 'label' in f[3]['props']]
    idx = rng.sample(labeled, min(len(labeled), sample // 2))
    rest = [i for i in range(len(feats)) if i not in set(idx)]
    idx += rng.sample(rest, min(len(rest), sample - len(idx)))   # 不帶 label 的不夠時，由剩下的補滿
    picked = [feats[i] for i in idx]
    problems = []
    n_label = sum(1 for *_, row in picked if 'label' in row['props'])
    for z_, x, y, row in picked:
        p = row['props']
        if layer in COMPOSITE:
            fid, gid = p.get('id'), p.get('geom_id')
            key = f'{fid}/{gid}'
            if fid is None or gid is None:
                problems.append(f'{key}：圖磚缺 id 或 geom_id 屬性')
                continue
            code, js, err = wfs_get(base, layer, {'CQL_FILTER': f'id={int(fid)} AND geom_id={int(gid)}'})
        else:
            fid = row['id']
            key = str(fid)
            if fid is None:
                problems.append(f'圖磚圖徵沒有 feature id（屬性 {p}）')
                continue
            code, js, err = wfs_get(base, layer, {'featureID': f'{layer}.{fid}'})
        if js is None:
            problems.append(f'{key}：GeoServer 回應 {code} {err}')
            continue
        gf = js.get('features', [])
        if len(gf) != 1:
            problems.append(f'{key}：GeoServer 查到 {len(gf)} 筆（應為 1）')
            continue
        g = gf[0]
        gp = g.get('properties', {})
        # feature id 要固定（pub.gt_pk_metadata）：單一主鍵是 <圖層>.<id>；複合主鍵 GeoServer 以「.」串接各欄位
        want = f'{layer}.{fid}.{gid}' if layer in COMPOSITE else f'{layer}.{fid}'
        if g.get('id') != want:
            problems.append(f'{key}：GeoServer feature id 為 {g.get("id")}，應為 {want}（gt_pk_metadata 未生效？）')
        for a in attrs:
            if not same(p.get(a), gp.get(a)):
                problems.append(f'{key}：屬性 {a} 圖磚={p.get(a)!r} GeoServer={gp.get(a)!r}')
        if layer in MULTI_MVT and gp.get('layer') != row['mvt']:
            problems.append(f'{key}：圖磚在 MVT 圖層 {row["mvt"]!r}，GeoServer 的 layer 是 {gp.get("layer")!r}')
        # 0073：新圖層的形狀也帶 name（點選清單用；標名稱的點不帶）
        if layer in MULTI_MVT and 'name' in p and p['name'] != gp.get('name'):
            problems.append(f'{key}：name 圖磚={p["name"]!r} GeoServer={gp.get("name")!r}')
        if 'label' in p and p['label'] not in (gp.get('name'), gp.get('short_name')):
            problems.append(f'{key}：label {p["label"]!r} 不等於 GeoServer 的 name {gp.get("name")!r} 或 short_name')
        # 同一名稱不標兩次（決策第 8 條補充）：有地標點的建物，名稱由點標，建物面不帶 label
        if layer == 'building' and 'label' in p and gp.get('has_landmark_point'):
            problems.append(f'{key}：建物已有地標點（has_landmark_point），建物圖磚不應帶 label')
        if g.get('geometry'):
            bx = geom_bbox(g['geometry'])
            tb = tile_bounds_3857(z_, x, y)
            if bx[2] < tb[0] or bx[0] > tb[2] or bx[3] < tb[1] or bx[1] > tb[3]:
                problems.append(f'{key}：GeoServer 幾何 {tuple(round(v) for v in bx)} 不在圖磚 {z_}/{x}/{y} 範圍內')
        else:
            problems.append(f'{key}：GeoServer 沒有幾何')
    msg = f'抽查 {len(picked)}（含 label {n_label}）／圖磚中 {len(feats)} 個圖徵'
    note = None
    if layer in LABELED and n_label == 0:
        note = f'{layer} 名稱標註：圖磚中沒有帶 label 的圖徵，label 比對沒有執行'
    return ('fail' if problems else 'pass'), msg, problems, note


def main():
    # Windows 主控台多為 cp950：無法編碼的字元以替代字元輸出，不讓整支中斷
    sys.stdout.reconfigure(errors='replace')
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--base', required=True, help='nginx 對外網址，例如 http://192.168.1.20:8088')
    ap.add_argument('--sample', type=int, default=30, help='每個圖層抽查幾個圖徵（預設 30）')
    ap.add_argument('--seed', type=int, default=None, help='抽樣亂數種子（重現用）')
    ap.add_argument('--layers', default=','.join(LAYERS), help='要檢查的圖層，逗號分隔')
    args = ap.parse_args()
    seed = args.seed if args.seed is not None else random.randrange(1 << 30)
    rng = random.Random(seed)
    base = args.base.rstrip('/')
    print(f'Martin <-> GeoServer 一致性（{base}，seed={seed}）')
    # 帳密從環境變數讀（不放指令列，不進 shell 歷史）；檢視者帳號即可。
    # 只設了 FGIS_USER 時在終端機問密碼（不顯示、不留紀錄），免得密碼寫進環境變數或交給別人代打
    # 都沒設、在終端機執行時：帳號也在這裡問（帳號一般輸入，密碼不顯示）
    if not os.environ.get('FGIS_USER') and sys.stdin.isatty():
        os.environ['FGIS_USER'] = input('檢視者以上的帳號（直接按 Enter 不登入）：').strip()
    if os.environ.get('FGIS_USER') and not os.environ.get('FGIS_PASSWORD') and sys.stdin.isatty():
        os.environ['FGIS_PASSWORD'] = getpass.getpass(f'{os.environ["FGIS_USER"]} 的密碼：')
    if os.environ.get('FGIS_USER') and os.environ.get('FGIS_PASSWORD'):
        user = login(base, os.environ['FGIS_USER'], os.environ['FGIS_PASSWORD'])
        print(f'已登入：{user["username"]}（{"、".join(g["name"] for g in user.get("groups", []))}）')
    else:
        print('沒有設定 FGIS_USER／FGIS_PASSWORD：不登入（GeoServer 會回 401，所有圖層都會失敗）')

    n = {'pass': 0, 'fail': 0, 'skip': 0}
    label = {'pass': '[通過]    ', 'fail': '[失敗]    ', 'skip': '[無法驗證]'}
    for layer in args.layers.split(','):
        st, msg, problems, note = check_layer(base, layer, args.sample, rng)
        n[st] += 1
        print(f'{label[st]} {layer}：{msg}' + (f'，問題 {len(problems)} 筆' if problems else ''))
        for line in problems[:20]:
            print(f'             - {line}')
        if len(problems) > 20:
            print(f'             …另有 {len(problems) - 20} 筆')
        if note:
            n['skip'] += 1
            print(f'{label["skip"]} {note}')
    print(f'\n通過 {n["pass"]}／失敗 {n["fail"]}／無法驗證 {n["skip"]}')
    sys.exit(1 if n['fail'] else 0)


if __name__ == '__main__':
    main()
