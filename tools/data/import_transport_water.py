"""交通、水系匯入：原臺中市 8 區的道路、鐵路、捷運、河川、水域（決策紀錄第 20 條補充 2026-10-17；資料來源紀錄 T01～T03、H01～H03）。

兩個階段（同 import_pilot.py）：

    python tools/data/import_transport_water.py prepare
        不連資料庫。讀 data/raw，整理成 data/work/import_trnwtr_<RUN>/ 下的 CSV（幾何為 WKB hex），印出統計。

    python tools/data/import_transport_water.py load [--trial N] [--sources T01,H01,…] [--replace]
        連資料庫寫入（一個交易）。--sources 只匯入這些來源的圖徵；--replace 重新匯入已匯入過的來源（人工改過的保留，見下）。連線取自環境變數 PGHOST、PGPORT、PGDATABASE、PGUSER、PGPASSWORD（密碼不要寫進檔案或指令列）。
        --trial N：只取前 N 個圖徵，寫入、強制執行延遲檢查、量時間，最後 ROLLBACK（不留資料）。

規則（使用者 2026-10-17 決定）：
- 範圍：與原臺中市 8 區（D02 鄉鎮界）相交的部分，幾何裁到 8 區內。
- 道路（T01 中心線 R0002；道路面 R0003 不使用；使用者 2026-10-18 決定）：
  - 名稱＝路名（R2B）＋巷（R2D）＋弄（R2E）。路、巷、弄各自獨立（中山路、中山路123巷、中山路123巷5弄是三個圖徵）。
  - 有名稱的：路名、巷、弄、平面／高架都相同，而且相連（端點 0.5 m 內）的路段合成一個圖徵，可跨行政區；不相連的同名路段分開。
  - 有編號的公路（國道、省道）：路段依行政區＋路名＋平面／高架各一個圖徵。
    0060 起不再建路線圖徵與路線成員（路線停用、之後重新設計，決策紀錄第 26 條）；已匯入的路線（國道1號、台74線）原樣保留、不比對。
  - 路名空白或「無名路」且沒有巷弄的，每段一個圖徵、沒有名稱。
  - 道路面：每段以總路寬 R2J 的一半緩衝（圓頭）後依圖徵合併；幾何的取得方式 derived_width（之後有正式道路面就整批替換）。
  - 分類：road_class() 依路名算出類別代碼，由資料庫的 TC_ROAD_CLASS 對照到分類（0038）。
  - 高架是屬性不是分類（使用者 2026-10-17：國道是等級、高架是建造方式）：attrs.level＝elevated，繪製順序由資料庫依層級調整。
    同名道路的平面與高架部分分成兩個圖徵（屬性掛在圖徵上）。
  - 等級：市區道路依區分級別 R2K 分「一級～四級道路」（TC_ROAD_CLASS 的 urban1～urban4，0051；合併的取最重要的）；
    出現級、名稱級、樣式由分類的顯示設定決定（決策紀錄第 24 條），中心線不再各自存出現級。
- 鐵路（T02）、捷運（T03）：依線名合併，只有中心線。
- 河川（使用者 2026-10-18 逐條決定，見 RIVER_OSM_LINE、RIVER_DROP）：名稱、代碼、河道面用水利署（H01），中心線用 OSM（H03），
  合成一個圖徵；H02 河川線不匯入（不是連續的中心線）；只有 H02 線、OSM 沒有同名的 7 條不匯入。
- OSM 水系（H03）：補水利署沒有的。面有 50% 以上面積在（保留的）H01 河道面內的不匯。水道 relation 只取成員沒有自己水道標籤的部分。
  有名稱的依（名稱、分類）合併，無名的每筆一個圖徵（使用者決定無名的也全部匯入）。
- 有名稱、只有面（沒有中心線）的水域，自動建主點（ST_PointOnSurface；名稱只標在主點，決策第 20 條）。
- 已匯入過（external_id 來源已存在）就中止；`load --sources T01 --replace` 重新匯入（同一個交易）。2026-10-19 起
  （使用者決定：人工改過的保留、差異列出來）不再整批刪除重建，依外部識別碼逐筆比對：新的新增；已有、沒人改過的保留圖徵編號、
  內容換成這一版；人工改過的（圖徵或形狀有來源為 manual 的異動紀錄，或參與過合併、拆開）不動，這一版的內容寫進
  core.import_conflict（path import:trnwtr）；來源已經沒有的不動，也列進衝突表（path import:missing）。差異清單另存 import_diff.csv。
"""
import collections
import csv
import json
import os
import pathlib
import re
import statistics
import sys
import time

import shapefile
import shapely
from pyproj import Transformer
from shapely.geometry import LineString, MultiLineString, MultiPolygon, Point, Polygon, shape
from shapely.ops import linemerge, polygonize, transform, unary_union

import store4326  # 同資料夾

ROOT = pathlib.Path(__file__).resolve().parents[2]
RUN = '2026-10-17'
OUT = ROOT / 'data' / 'work' / f'import_trnwtr_{RUN}'
RAW = ROOT / 'data' / 'raw'
T01 = RAW / 'T01_datagov_177459/2026-10-17/extracted'
T02 = RAW / 'T02_datagov_73220/2026-10-17/extracted/RAIL_1150409.shp'
T03 = RAW / 'T03_datagov_73222/2026-10-17/extracted/MRT_1150409.shp'
H01 = RAW / 'H01_datagov_25781/2026-10-17/extracted/riverpoly/riverpoly.shp'
H02 = RAW / 'H02_datagov_25780/2026-10-17/extracted/riverlin/riverlin.shp'
H03 = RAW / 'osm_water/2026-10-16_taichung_old8/osm_water.json'
TOWN = RAW / 'nlsc_town_1120317/extracted/TOWN_MOI_1120317.shp'
OLD8 = {f'660000{n:02d}' for n in range(10, 90, 10)}

DUP_AREA_SHARE = 0.5                           # OSM 面與 H01 重複的判斷

# 河川中心線的來源，使用者 2026-10-18 逐條決定（決策紀錄第 20 條補充；檢視頁 tools/check/river_review.py）：
# H02 不是連續的中心線（片段、偏離河道面），一律不匯入。
# A 類（H02 與 OSM 都有）與麻園溪：名稱、代碼、河道面用水利署，中心線用這裡列的 OSM 線（依 OSM 名稱），合成一個圖徵；
#   那些 OSM 線不再單獨成為圖徵，名稱不同的存成別名。廓子溪＝OSM 的廓子溪＋廍子溪（寫法不同）；大里溪只用同名的（大坑溪是另一條河）。
RIVER_OSM_LINE = {
    '大里溪': ('大里溪',), '大坑溪': ('大坑溪',), '港尾子溪': ('港尾子溪',), '土庫溪': ('土庫溪',), '筏子溪': ('筏子溪',),
    '旱溪': ('旱溪',), '大湖坑': ('大湖坑',), '橫坑': ('橫坑',), '濁水坑': ('濁水坑',), '楓樹腳溪': ('楓樹腳溪',),
    '清水坑': ('清水坑',), '北坑': ('北坑溪',), '二重溪': ('二重溪',), '土地公坑': ('土地公坑',), '廓子溪': ('廓子溪', '廍子溪'),
    '番仔城坑': ('番仔城坑',), '甕仔坑': ('甕仔坑',), '楓樹腳溪支線': ('楓樹腳溪支線',),
    '麻園溪': ('麻園頭溪',),                      # D 類（水利署只有河道面），補 OSM 的中心線
}
# B 類（只有 H02 線，OSM 沒有同名的）：整條不匯入，附帶的小塊河道面也不用（None＝無名的 H02 線）
RIVER_DROP = {'苧園坑', '太平一圳', '紅菜坑', '鎮平溪支線', '廓子埤支線', '南勢溪', None}
FEATURE_COLS = ['key', 'name', 'scheme', 'code', 'source', 'attrs']
NAME_COLS = ['key', 'name', 'name_type']
# dissolved：併進這個形狀的部分（JSON 陣列；0059 起水利署河道面併進同名 OSM 面時記，寫進 core.geom_dissolved），沒有就空白
GEOM_COLS = ['key', 'role', 'source', 'method', 'min_zoom', 'geom', 'dissolved']


# ============================================================
# 幾何工具
# ============================================================
def old8_area():
    r = shapefile.Reader(str(TOWN), encoding='utf-8')
    names = [f[0] for f in r.fields[1:]]
    tr = Transformer.from_crs(3824, 3826, always_xy=True).transform
    parts = [transform(tr, shape(s.shape.__geo_interface__)) for s in r.iterShapeRecords()
             if str(dict(zip(names, s.record))['TOWNCODE']) in OLD8]
    return unary_union(parts).buffer(0)


def only_lines(g):
    """裁切結果只留線（core.geom 不收 GeometryCollection、點）"""
    parts = [p for p in shapely.get_parts(shapely.force_2d(g)) if p.geom_type in ('LineString', 'MultiLineString') and not p.is_empty]
    flat = [q for p in parts for q in (p.geoms if p.geom_type == 'MultiLineString' else [p]) if q.length > 0]
    return flat


def only_polys(g):
    g = shapely.make_valid(shapely.force_2d(g))
    flat = []
    for p in shapely.get_parts(g):
        if p.geom_type == 'Polygon' and p.area > 0:
            flat.append(p)
        elif p.geom_type == 'MultiPolygon':
            flat.extend(q for q in p.geoms if q.area > 0)
        elif p.geom_type == 'GeometryCollection':
            flat.extend(only_polys(p))
    return flat


def as_multiline(lines):
    merged = linemerge(MultiLineString(lines)) if len(lines) > 1 else lines[0]
    return merged if merged.geom_type == 'MultiLineString' else MultiLineString([merged])


def as_multipolygon(polys):
    u = unary_union(polys)
    parts = only_polys(u)
    out = MultiPolygon(parts) if parts else None
    if out is not None and not out.is_valid:
        out = MultiPolygon(only_polys(shapely.make_valid(out)))
    return out


def hexwkb(g):
    return shapely.to_wkb(g, hex=True, output_dimension=2)


# ============================================================
# 道路（T01）
# ============================================================
def road_class(name):
    """道路類別代碼（TC_ROAD_CLASS，0038 對照到分類）。使用者 2026-10-17 決定的規則；高架不在這裡（是屬性）"""
    if '國1' in name or '高速公路' in name:
        return 'national'
    if '台74' in name or '快速公路' in name:
        return 'provincial'
    return 'urban'


ROUTE_RE = {'national': re.compile(r'國(\d+)'), 'provincial': re.compile(r'台(\d+)')}
CONNECT_M = 0.5   # 同名路段相連的判斷：端點相距 0.5 m 以內（T01 的路段在路口共用端點）


def route_code(cls, name):
    """有編號的公路：('國1', '國道1號')、('台74', '台74線')；不是就 None"""
    m = ROUTE_RE.get(cls) and ROUTE_RE[cls].search(name)
    if not m:
        return None
    n = m.group(1)
    return (f'國{n}', f'國道{n}號') if cls == 'national' else (f'台{n}', f'台{n}線')


def components(items):
    """同名路段依相連分組（端點相距 CONNECT_M 以內就相連）；items 是 [(幾何, …)]，回傳索引的分組"""
    geoms_ = [it[0] for it in items]
    tree = shapely.STRtree(geoms_)
    parent = list(range(len(items)))

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a
    for a, g in enumerate(geoms_):
        for b in tree.query(g.buffer(CONNECT_M)):
            if b > a and g.distance(geoms_[b]) <= CONNECT_M:
                parent[find(a)] = find(b)
    out = collections.defaultdict(list)
    for a in range(len(items)):
        out[find(a)].append(a)
    return list(out.values())


def roads(area, prep, features, geoms, names, stats):
    """道路（使用者 2026-10-18 決定）：
    - 有編號的公路（國道、省道）：路段依「行政區＋路名＋平面／高架」各一個圖徵，另建一個路線圖徵（國道1號、台74線）依序連結路段；
      搜尋回傳路線（路段名稱是路線的別名）。
    - 有名稱的其他道路：同名而且相連的才合併，可跨區（臺灣大道跨中區、西區、西屯區是一條；豐原與北區的中山路是兩條）。
    - 無名：每段一個圖徵。"""
    r = shapefile.Reader(str(next(T01.glob('*R0002*.shp'))), encoding='utf-8')
    flds = [f[0] for f in r.fields[1:]]
    named = collections.defaultdict(list)       # (路名, 巷, 弄, 高架) → [(幾何, 線, 屬性)]
    groups = collections.OrderedDict()           # 圖徵鍵 → 合併中的資料
    seq = 0

    def add(key, name, cls, lines, d, g, elevated):
        grp = groups.setdefault(key, {'name': name or None, 'cls': cls, 'lines': [], 'bufs': [], 'levels': [], 'widths': [],
                                      'ids': [], 'districts': set(), 'elevated': elevated})
        grp['lines'].extend(lines)
        w = d['R2J']
        if isinstance(w, (int, float)) and w > 0:
            grp['bufs'].append(g.buffer(float(w) / 2, quad_segs=4))
            grp['widths'].append(float(w))
        else:
            stats['道路段沒有路寬（不推出面）'] += 1
        if isinstance(d['R2K'], int):
            grp['levels'].append(d['R2K'])
        grp['ids'].append(d['ID'])
        grp['districts'].add(d['R2C'])

    for s_, rec in zip(r.iterShapes(), r.records()):
        g = shapely.force_2d(shape(s_.__geo_interface__))
        if not prep.intersects(g):
            continue
        d = dict(zip(flds, rec))
        lines = only_lines(g.intersection(area))
        if not lines:
            continue
        stats['道路中心線段'] += 1
        base = '' if d['R2B'] in ('', '無名路') else d['R2B']
        name = f"{base}{d['R2D'] or ''}{d['R2E'] or ''}".strip()
        elevated = d['R2S'] == '高架路段'
        cls = road_class(name)
        seq += 1
        if not name:
            add(f'road|seg|{seq}', None, cls, lines, d, g, elevated)
        elif route_code(cls, name):
            code = route_code(cls, name)[0]
            add(f"road|hw|{code}|{d['R2C']}|{name}|{'E' if elevated else 'G'}", name, cls, lines, d, g, elevated)
        else:
            named[(d['R2B'], d['R2D'], d['R2E'], elevated)].append((MultiLineString(lines), lines, d, g, name, cls))
    # 同名而且相連的才合併
    for (r2b, r2d, r2e, elevated), items in named.items():
        for comp in components(items):
            first = min(items[k][2]['ID'] for k in comp)
            key = f"road|{r2b}|{r2d}|{r2e}|{'E' if elevated else 'G'}|{first}"
            for k in comp:
                _, lines, d, g, name, cls = items[k]
                add(key, name, cls, lines, d, g, elevated)
        if len(components(items)) > 1:
            stats['同名但不相連、分成多個圖徵的路名'] += 1

    for key, grp in groups.items():
        level = min(grp['levels']) if grp['levels'] else 4
        districts = sorted(grp['districts'])
        attrs = {'road_level': level, 'districts': districts, 't01_ids': grp['ids']}
        if grp['widths']:
            attrs['width_m'] = {'min': min(grp['widths']), 'max': max(grp['widths']), 'median': statistics.median(grp['widths'])}
        if grp['elevated']:
            attrs['level'] = 'elevated'
        # 市區道路依 R2K 分級（0051）；國道、省道不分
        code = f'urban{level}' if grp['cls'] == 'urban' and level in (1, 2, 3, 4) else grp['cls']
        features.append([key, grp['name'] or '', 'TC_ROAD_CLASS', code, 'T01', json.dumps(attrs, ensure_ascii=False)])
        cl = as_multiline(grp['lines'])
        geoms.append([key, 'centerline', 'T01', 'tc_road', '', hexwkb(cl)])
        if grp['bufs']:
            surf = as_multipolygon([b.intersection(area) for b in grp['bufs']])
            if surf is not None:
                geoms.append([key, 'surface', 'T01', 'derived_width', '', hexwkb(surf)])
        stats[f"道路圖徵（{code}）"] += 1
        stats['道路圖徵：有名稱' if grp['name'] else '道路圖徵：無名（每段一筆）'] += 1
        if len(districts) > 1:
            stats['道路圖徵：跨行政區'] += 1


# ============================================================
# 鐵路（T02）、捷運（T03）
# ============================================================
def rails(area, prep, features, geoms, stats):
    for path, src, label in ((T02, 'T02', 'rail'), (T03, 'T03', 'mrt')):
        r = shapefile.Reader(str(path), encoding='utf-8')
        flds = [f[0] for f in r.fields[1:]]
        groups = collections.OrderedDict()
        for s, rec in zip(r.iterShapes(), r.records()):
            g = shapely.force_2d(shape(s.__geo_interface__))
            if not prep.intersects(g):
                continue
            d = dict(zip(flds, rec))
            lines = only_lines(g.intersection(area))
            if not lines:
                continue
            if label == 'rail':
                name = d['RAILNAME'] or ''
                code = 'hsr' if '高鐵' in name else 'tra'
                ext = d['RAILID']
            else:
                name = f"{d['MRTSYS'] or ''}{d['MRTCODE'] or ''}"
                code = 'mrt'
                ext = d['MRTID']
            key = f'{label}|{name}' if name else f'{label}|seg|{ext}'
            grp = groups.setdefault(key, {'name': name or None, 'code': code, 'lines': [], 'ids': []})
            grp['lines'].extend(lines)
            grp['ids'].append(ext)
            stats[f'{label} 線段'] += 1
        for key, grp in groups.items():
            features.append([key, grp['name'] or '', 'NLSC_TRN', grp['code'], src,
                             json.dumps({'nlsc_ids': grp['ids']}, ensure_ascii=False)])
            geoms.append([key, 'centerline', src, 'nlsc_trn', '', hexwkb(as_multiline(grp['lines']))])
            stats[f'{label} 圖徵'] += 1


# ============================================================
# 河川（H01 面、H02 線）
# ============================================================
def rivers(area, prep, features, geoms, stats):
    by_name = collections.OrderedDict()
    seq = 0
    r = shapefile.Reader(str(H01), encoding='utf-8')
    flds = [f[0] for f in r.fields[1:]]
    for s, rec in zip(r.iterShapes(), r.records()):
        g = shapely.make_valid(shapely.force_2d(shape(s.__geo_interface__)))
        if not prep.intersects(g):
            continue
        d = dict(zip(flds, rec))
        polys = only_polys(g.intersection(area))
        if not polys:
            continue
        seq += 1
        name = (d['RIVER_NAME'] or '').strip()
        key = f'river|{name}' if name else f'river|poly|{seq}'
        grp = by_name.setdefault(key, {'name': name or None, 'polys': [], 'lines': [], 'codes': set(), 'from': set()})
        grp['polys'].extend(polys)
        if d['RIVER_CODE'] not in (None, '', 'None', '0'):
            grp['codes'].add(str(d['RIVER_CODE']))
        if d['RIVER_FROM']:
            grp['from'].add(d['RIVER_FROM'])
        stats['H01 河道面（8 區內）'] += 1
    r = shapefile.Reader(str(H02), encoding='utf-8')
    flds = [f[0] for f in r.fields[1:]]
    for s, rec in zip(r.iterShapes(), r.records()):
        g = shapely.force_2d(shape(s.__geo_interface__))
        if not prep.intersects(g):
            continue
        d = dict(zip(flds, rec))
        lines = only_lines(g.intersection(area))
        if not lines:
            continue
        seq += 1
        name = (d['NAME'] or '').strip()
        key = f'river|{name}' if name else f'river|line|{seq}'
        grp = by_name.setdefault(key, {'name': name or None, 'polys': [], 'lines': [], 'codes': set(), 'from': set()})
        grp['lines'].extend(lines)
        if d['FROM']:
            grp['from'].add(d['FROM'])
        stats['H02 河川線（8 區內）'] += 1
    # 使用者的逐條決定（RIVER_OSM_LINE、RIVER_DROP）要與資料的分類一致；不一致就停下來，不默默改變結果
    with_lines = {grp['name'] for grp in by_name.values() if grp['lines']}
    names_all = {grp['name'] for grp in by_name.values()}
    if with_lines - set(RIVER_OSM_LINE) != RIVER_DROP:
        sys.exit(f'H02 河川與逐條決定不符：有線但沒決定 {sorted(map(str, with_lines - set(RIVER_OSM_LINE) - RIVER_DROP))}、'
                 f'決定不匯但沒有線 {sorted(map(str, RIVER_DROP - with_lines))}')
    if set(RIVER_OSM_LINE) - names_all:
        sys.exit(f'RIVER_OSM_LINE 的河在水利署資料裡找不到：{sorted(set(RIVER_OSM_LINE) - names_all)}')
    h01_all = []
    claims = {}                                       # OSM 名稱 → 水利署圖徵鍵（osm_water 把那些線併進來）
    for key, grp in by_name.items():
        if grp['name'] in RIVER_DROP and grp['lines']:
            stats['水利署河川：B 類不匯入（使用者 2026-10-18）'] += 1
            continue
        attrs = {}
        if grp['codes']:
            attrs['river_code'] = sorted(grp['codes'])
        if grp['from']:
            attrs['river_system'] = sorted(grp['from'])
        features.append([key, grp['name'] or '', 'WRA_RIVER', 'river', 'H01', json.dumps(attrs, ensure_ascii=False)])
        if grp['lines']:
            stats['水利署河川：H02 線不匯入、中心線改用 OSM'] += 1
        osm_line = RIVER_OSM_LINE.get(grp['name'])
        for on in osm_line or ():
            claims[on] = key
        mp = as_multipolygon(grp['polys']) if grp['polys'] else None
        if mp is None:
            sys.exit(f'水利署河川 {grp["name"]} 沒有河道面（不應該發生：有線的都在 RIVER_OSM_LINE 或 RIVER_DROP）')
        geoms.append([key, 'surface', 'H01', 'wra_river', '', hexwkb(mp)])
        h01_all.append(mp)
        if not osm_line and grp['name']:
            geoms.append([key, 'anchor', 'H01', 'wra_river', '', hexwkb(mp.point_on_surface())])
            stats['水利署：只有面、有名稱，自動建主點'] += 1
        stats['河川圖徵（水利署）'] += 1
        stats['河川圖徵：面＋OSM 中心線' if osm_line else '河川圖徵：只有面'] += 1
    return (unary_union(h01_all) if h01_all else None), claims


# ============================================================
# OSM 水系（H03）
# ============================================================
def osm_class_key(tags):
    """OSM 標籤 → 0038 的對照代碼與幾何角色；不收的回 None"""
    ww = tags.get('waterway')
    if ww in ('river', 'stream', 'canal', 'drain', 'ditch'):
        return f'waterway={ww}', 'centerline'
    if ww == 'riverbank' or tags.get('water') in ('river', 'stream', 'canal', 'drain', 'ditch'):
        return 'waterway=river', 'surface'          # 河道面：多半與 H01 重複，重複的不匯
    if tags.get('natural') == 'water':
        w = tags.get('water')
        if w in ('lake', 'pond', 'reservoir', 'basin', 'wastewater'):
            return f'water={w}', 'surface'
        return 'natural=water', 'surface'
    if tags.get('landuse') in ('reservoir', 'basin'):
        return f"landuse={tags['landuse']}", 'surface'
    return None


def osm_geometry(el, role, own_ways=frozenset()):
    """own_ways：本身就有水道標籤、會單獨收錄的 way。水道 relation（中心線）只取其餘的成員，否則同一段河收兩次，
    而且 relation 的名稱會蓋過成員自己的名稱（大里溪 relation 的 9 個成員有 6 個叫大坑溪；2026-10-18 實測 420 個成員有 388 個重複）"""
    tr = Transformer.from_crs(4326, 3826, always_xy=True).transform
    if el['type'] == 'way':
        pts = [(p['lon'], p['lat']) for p in el.get('geometry') or []]
        if len(pts) < 2:
            return None
        if role == 'surface':
            if len(pts) < 4 or pts[0] != pts[-1]:
                return None
            g = Polygon(pts)
        else:
            g = LineString(pts)
        return transform(tr, g)
    # relation：多個成員
    outers, inners, lines = [], [], []
    for m in el.get('members') or []:
        pts = [(p['lon'], p['lat']) for p in m.get('geometry') or []]
        if m.get('type') != 'way' or len(pts) < 2:
            continue
        if role == 'centerline' and m.get('ref') in own_ways:
            continue
        ls = LineString(pts)
        (inners if m.get('role') == 'inner' else outers if role == 'surface' else lines).append(ls)
    if role == 'centerline':
        return transform(tr, MultiLineString(lines)) if lines else None
    if not outers:
        return None
    # unary_union 把成員的線接好（節點化）再 polygonize；不用 linemerge（只有一條線時會報錯）
    shell = unary_union(list(polygonize(unary_union(outers))))
    if inners:
        shell = shell.difference(unary_union(list(polygonize(unary_union(inners)))))
    return transform(tr, shell) if not shell.is_empty else None


def osm_water(area, prep, h01, claims, features, geoms, names, stats):
    """claims：OSM 名稱 → 水利署河川的圖徵鍵（RIVER_OSM_LINE）；那些名稱的中心線併進水利署的圖徵，不單獨成為圖徵"""
    els = json.loads(H03.read_text(encoding='utf-8'))['elements']
    h01p = shapely.prepared.prep(h01) if h01 is not None else None
    groups = collections.OrderedDict()
    named = collections.defaultdict(list)          # 名稱 → [OSM 元素]
    own_ways = frozenset(e['id'] for e in els if e['type'] == 'way'
                         and (osm_class_key(e.get('tags') or {}) or (None, None))[1] == 'centerline')
    # 名稱只寫在 relation 上的（梅川、旱溪排水等 12 條，成員 way 沒有 name）：沒有名稱的成員 way 沿用 relation 的名稱
    rel_name = {}
    for e in els:
        rt = e.get('tags') or {}
        if e['type'] == 'relation' and rt.get('waterway') and (rt.get('name') or '').strip():
            for m in e.get('members') or []:
                if m.get('type') == 'way' and m.get('ref') in own_ways:
                    rel_name.setdefault(m['ref'], rt['name'].strip())
    for el in els:
        tags = el.get('tags') or {}
        ck = osm_class_key(tags)
        if ck is None:
            stats['OSM：標籤不收'] += 1
            continue
        code, role = ck
        g = osm_geometry(el, role, own_ways)
        if g is None or g.is_empty:
            if el['type'] == 'relation' and role == 'centerline':
                stats['OSM 水道 relation：成員都已單獨收錄（不再收）'] += 1
            else:
                stats['OSM：幾何不完整（略過）'] += 1
            continue
        if not prep.intersects(g):
            continue
        if role == 'centerline':
            parts = only_lines(g.intersection(area))
            if not parts:
                continue
        else:
            parts = only_polys(g.intersection(area))
            if not parts:
                continue
            mp = MultiPolygon(parts)
            if h01p is not None and h01p.intersects(mp) and mp.intersection(h01).area >= DUP_AREA_SHARE * mp.area:
                stats['OSM 面：與水利署河道面重複（不匯）'] += 1
                continue
        name = (tags.get('name') or '').strip()
        if not name and el['type'] == 'way' and el['id'] in rel_name:
            name = rel_name[el['id']]
            stats['OSM 線：名稱取自所屬 relation'] += 1
        osm_id = f"{el['type']}/{el['id']}"
        stats[f'OSM 收錄：{code}（{role}）'] += 1
        item = {'code': code, 'role': role, 'parts': parts, 'id': osm_id}
        if name:
            named[name].append(item)
        else:
            groups[f'osm|{osm_id}'] = mk_group(None, code, [item])
    frow = {f[0]: f for f in features}
    wra_row = {g[0]: g for g in geoms if g[0] in frow and g[1] == 'surface' and g[2] == 'H01'}
    wra_surface = {k: shapely.from_wkb(bytes.fromhex(g[5])) for k, g in wra_row.items()}
    # 被水利署河川認領的名稱（RIVER_OSM_LINE）：中心線、同名的 OSM 河道面都併進那個圖徵（中心線的來源記 H03、osm）；
    # OSM 面只取水利署河道面沒蓋到的部分（不疊兩層），與水利署的面合成一個形狀（0059：同一種角色只能有一個形狀；
    # 兩塊沿邊界相接，只收成 MultiPolygon 是無效的幾何，所以 dissolve）。來源記水利署，OSM 補的部分記在 core.geom_dissolved。
    # OSM 編號記在 attrs.osm_ids，名稱不同的存別名
    miss = {n for n in claims if not any(it['role'] == 'centerline' for it in named.get(n, []))}
    if miss:
        sys.exit(f'RIVER_OSM_LINE 指定的 OSM 線找不到：{sorted(miss)}')
    claimed = collections.defaultdict(list)
    for n in [n for n in named if n in claims]:
        claimed[claims[n]].append((n, named.pop(n)))
    for wkey, lst in claimed.items():
        row = frow[wkey]
        items = [it for _, its in lst for it in its]
        attrs = json.loads(row[5])
        attrs['osm_ids'] = sorted({it['id'] for it in items})
        row[5] = json.dumps(attrs, ensure_ascii=False)
        geoms.append([wkey, 'centerline', 'H03', 'osm', '',
                      hexwkb(as_multiline([q for it in items if it['role'] == 'centerline' for q in it['parts']]))])
        polys = [q for it in items if it['role'] == 'surface' for q in it['parts']]
        if polys:
            extra = as_multipolygon([q for q in only_polys(unary_union(polys).difference(wra_surface[wkey])) if q.area >= 1])
            if extra is not None:
                g = wra_row[wkey]
                g[5] = hexwkb(as_multipolygon([wra_surface[wkey], extra]))
                g.append(json.dumps([{'source': 'H03', 'method': 'osm', 'area_m2': round(extra.area, 1),
                                      'why': '匯入：水利署河道面沒蓋到的部分以同名 OSM 河道面補上'}], ensure_ascii=False))
                stats['水利署河川：併入同名 OSM 河道面（水利署沒蓋到的部分，與水利署的面合成一個）'] += 1
        for on in sorted({n for n, _ in lst} - {row[1]}):
            names.append([wkey, on, 'alias'])
            stats['水利署河川：OSM 名稱不同，存成別名'] += 1
        stats['水利署河川：併入 OSM 中心線'] += 1
        stats['OSM 元素：併入水利署河川（不單獨成圖徵）'] += len(items)
    # 其他有名稱的（使用者 2026-10-18 決定）：同名而且相連（相距 CONNECT_M 內，與道路同一規則）的線與面合成一個圖徵，
    # 不相連的同名水道分開；分類取最長的線（沒有線取面積最大的面）
    for n, items in named.items():
        comps = components([(unary_union(it['parts']),) for it in items])
        if len(comps) > 1:
            stats['OSM 有名稱：同名不相連、分成多個圖徵的名稱'] += 1
        for ci, comp in enumerate(sorted(comps, key=min), start=1):
            its = [items[x] for x in comp]
            g = mk_group(n, None, its)
            if len({it['code'] for it in its}) > 1:
                stats['OSM 有名稱：合併了不同分類的圖徵'] += 1
            groups[f'osm|{n}|{ci}'] = g
    for key, grp in groups.items():
        mp = as_multipolygon(grp['polys']) if grp['polys'] else None
        if not grp['lines'] and mp is None:
            continue
        features.append([key, grp['name'] or '', 'OSM', grp['code'], 'H03', json.dumps({'osm_ids': grp['ids']}, ensure_ascii=False)])
        if grp['lines']:
            geoms.append([key, 'centerline', 'H03', 'osm', '', hexwkb(as_multiline(grp['lines']))])
        if mp is not None:
            geoms.append([key, 'surface', 'H03', 'osm', '', hexwkb(mp)])
            if grp['name'] and not grp['lines']:
                geoms.append([key, 'anchor', 'H03', 'osm', '', hexwkb(mp.point_on_surface())])
                stats['OSM：只有面、有名稱，自動建主點'] += 1
        stats['OSM 圖徵：有名稱' if grp['name'] else 'OSM 圖徵：無名（每筆一個）'] += 1


def mk_group(name, code, items):
    """OSM 元素合成一個圖徵的資料；code 為 None 時取最長的線的分類，沒有線取面積最大的面"""
    lines = [q for it in items if it['role'] == 'centerline' for q in it['parts']]
    polys = [q for it in items if it['role'] == 'surface' for q in it['parts']]
    if code is None:
        w = collections.Counter()
        for it in items:
            if it['role'] == 'centerline':
                w[it['code']] += sum(q.length for q in it['parts'])
        if not w:
            for it in items:
                w[it['code']] += sum(q.area for q in it['parts'])
        code = max(sorted(w), key=lambda c: w[c])
    return {'name': name, 'code': code, 'lines': lines, 'polys': polys, 'ids': [it['id'] for it in items]}


# ============================================================
# prepare / load
# ============================================================
def write_csv(name, header, rows):
    OUT.mkdir(parents=True, exist_ok=True)
    with open(OUT / name, 'w', encoding='utf-8', newline='') as fh:
        w = csv.writer(fh)
        w.writerow(header)
        w.writerows(rows)
    return len(rows)


def prepare():
    t0 = time.time()
    area = old8_area()
    prep = shapely.prepared.prep(area)
    features, geoms, names = [], [], []
    stats = collections.Counter()
    roads(area, prep, features, geoms, names, stats)
    print(f'道路：{time.time() - t0:.0f} s', flush=True)
    rails(area, prep, features, geoms, stats)
    h01, claims = rivers(area, prep, features, geoms, stats)
    print(f'鐵路、捷運、河川：{time.time() - t0:.0f} s', flush=True)
    osm_water(area, prep, h01, claims, features, geoms, names, stats)
    keys = [f[0] for f in features]
    dup = [k for k, n in collections.Counter(keys).items() if n > 1]
    if dup:
        sys.exit(f'圖徵鍵重複（程式錯誤）：{dup[:5]}')
    # 0059：同一筆、同一種角色只能有一個形狀（資料庫有唯一索引；單線標記在載入時才決定，這裡每種角色一個）
    dup = [k for k, n in collections.Counter((g[0], g[1]) for g in geoms if g[1] != 'entrance').items() if n > 1]
    if dup:
        sys.exit(f'同一筆有兩個以上同一種角色的形狀（程式錯誤）：{dup[:5]}')
    geoms = [g + [''] * (len(GEOM_COLS) - len(g)) for g in geoms]
    nf = write_csv('features.csv', FEATURE_COLS, features)
    ng = write_csv('geoms.csv', GEOM_COLS, geoms)
    write_csv('names.csv', NAME_COLS, names)
    stats['圖徵合計'] = nf
    stats['幾何合計'] = ng
    for k in sorted(stats):
        print(f'  {k}：{stats[k]:,}')
    (OUT / 'stats.json').write_text(json.dumps(dict(stats), ensure_ascii=False, indent=1), encoding='utf-8')
    print(f'輸出 {OUT}（{time.time() - t0:.0f} s）')


def set_session(cur, **kv):
    for k, v in kv.items():
        cur.execute('SELECT set_config(%s, %s, true)', (f'fgis.{k}', v))


def copy_csv(cur, table, name, keep=None, key_cols=(0,)):
    """CSV → 暫存表；keep 是要留的圖徵鍵（None＝全部），key_cols 是這個檔裡哪幾欄是圖徵鍵（都要在 keep 裡）"""
    # 合併後的道路面、河道面很大，WKB hex 超過 csv 預設的單欄上限 131,072 字元（_csv.Error: field larger than field limit）。
    # Windows 的 C long 是 32 位元，不能用 sys.maxsize
    csv.field_size_limit(2**31 - 1)
    with open(OUT / name, encoding='utf-8', newline='') as fh:
        rd = csv.reader(fh)
        cols = next(rd)
        with cur.copy(f"COPY {table} ({', '.join(cols)}) FROM STDIN") as cp:
            for row in rd:
                if keep is not None and not all(row[c] in keep for c in key_cols):
                    continue
                cp.write_row([v if v != '' else None for v in row])


SOURCES = ('T01', 'T02', 'T03', 'H01', 'H02', 'H03')


def load(trial=None, sources=SOURCES, replace=False):
    import psycopg
    for k in ('PGHOST', 'PGPORT', 'PGDATABASE', 'PGUSER', 'PGPASSWORD'):
        if not os.environ.get(k):
            sys.exit(f'缺少環境變數 {k}（密碼請以 $env:PGPASSWORD 設定，不要寫進檔案或指令列）')
    if not (OUT / 'features.csv').exists():
        sys.exit('先執行 prepare')
    bad = [x for x in sources if x not in SOURCES]
    if bad:
        sys.exit(f'--sources 只能是 {",".join(SOURCES)}（收到 {bad}）')
    # 要匯入的圖徵鍵：來源在 sources 裡的；試算時只取前 N 個
    csv.field_size_limit(2**31 - 1)
    with open(OUT / 'features.csv', encoding='utf-8', newline='') as fh:
        rows = [r for r in csv.DictReader(fh) if r['source'] in sources]
    keep = {r['key'] for r in rows[:trial] if r} if trial else {r['key'] for r in rows}

    t0 = t_all = time.time()

    def step(label):
        nonlocal t0
        t = time.time()
        print(f'  {label}：{t - t0:.1f} s', flush=True)
        t0 = t

    with psycopg.connect(autocommit=False) as conn, conn.cursor() as cur:
        cur.execute("SELECT count(*) FROM core.data_source WHERE code = ANY (%s)", (list(SOURCES),))
        if cur.fetchone()[0] != len(SOURCES):
            sys.exit('資料庫還沒有 0038 的資料來源（先部署 migration 0038）')
        store4326.create(cur)
        set_session(cur, source=f'import:transport_water {RUN}', reason=f'import_transport_water {RUN}',
                    change_log='keys', defer_village='on')
        # 已匯入過的（使用者 2026-10-19：重新匯入時人工改過的保留、差異列出來；決策紀錄第 17 條補充「開放水系的編輯」）：
        # 不再整批刪除重建，依外部識別碼（FGIS_TRNWTR＋鍵＋來源）逐筆比對——
        #   新的：新增；已有、沒人改過：保留圖徵編號，內容（名稱、分類、別名、形狀）換成這一版；
        #   人工改過的：不動，這一版的內容寫進 core.import_conflict（待確認）；來源已經沒有的：不動，也列進衝突表。
        # 「人工改過」＝圖徵或它的形狀有來源為 manual 的異動紀錄（編輯頁的寫入一律記 manual），或參與過合併、拆開
        cur.execute("""CREATE TEMP TABLE old_f ON COMMIT DROP AS
                       SELECT e.external_id AS key, e.feature_id AS fid, false AS edited FROM core.external_id e
                       WHERE e.scheme = 'FGIS_TRNWTR' AND e.source_code = ANY (%s)
                         AND e.external_id NOT LIKE 'route|%%'""", (list(sources),))
        # ↑ 0060：路線停用，已匯入的路線（route|國1、route|台74）原樣保留，不比對、不列進「來源已經沒有」
        cur.execute('SELECT count(*) FROM old_f')
        n_old = cur.fetchone()[0]
        if n_old and not replace:
            sys.exit(f'來源 {",".join(sources)} 已匯入過 {n_old} 個圖徵；要重新匯入加 --replace（人工改過的會保留，見檔頭）')
        cur.execute("""UPDATE old_f o SET edited = true
                       WHERE EXISTS (SELECT 1 FROM core.change_log c
                                     WHERE c.table_name = 'core.feature' AND c.row_key = jsonb_build_object('id', o.fid) AND c.source = 'manual')
                          OR EXISTS (SELECT 1 FROM core.feature_geom fg JOIN core.change_log c
                                       ON c.table_name = 'core.geom' AND c.row_key = jsonb_build_object('id', fg.geom_id) AND c.source = 'manual'
                                     WHERE fg.feature_id = o.fid)
                          OR EXISTS (SELECT 1 FROM core.feature_relation r
                                     WHERE (r.from_feature = o.fid OR r.to_feature = o.fid) AND r.rel_type IN ('merged_into', 'split_from'))""")
        cur.execute('SELECT count(*) FILTER (WHERE edited) FROM old_f')
        n_edited = cur.fetchone()[0]
        step(f'比對舊的匯入（{n_old} 個圖徵，人工改過 {n_edited} 個）')
        cur.execute('CREATE TEMP TABLE stg_f (key text, name text, scheme text, code text, source text, attrs jsonb, '
                    'fid bigint, type_code text) ON COMMIT DROP')
        cur.execute('CREATE TEMP TABLE stg_g (key text, role text, source text, method text, min_zoom smallint, geom text, '
                    'dissolved jsonb, gid bigint, ord serial) ON COMMIT DROP')
        cur.execute('CREATE TEMP TABLE stg_n (key text, name text, name_type text) ON COMMIT DROP')
        copy_csv(cur, 'stg_f', 'features.csv', keep)
        copy_csv(cur, 'stg_g', 'geoms.csv', keep)
        copy_csv(cur, 'stg_n', 'names.csv', keep)
        cur.execute("""UPDATE stg_f s SET type_code = m.feature_type_code
                       FROM core.feature_type_mapping m WHERE m.scheme_code = s.scheme AND m.external_code = s.code""")
        cur.execute('SELECT scheme, code, count(*) FROM stg_f WHERE type_code IS NULL GROUP BY 1, 2')
        missing = cur.fetchall()
        if missing:
            sys.exit(f'分類對照不到（0038、0041 的對照表缺）：{missing}')
        # 已有的沿用原本的圖徵編號；kind：new 新增、update 換內容、keep 人工改過不動
        cur.execute('ALTER TABLE stg_f ADD COLUMN kind text')
        cur.execute("""UPDATE stg_f s SET fid = o.fid, kind = CASE WHEN o.edited THEN 'keep' ELSE 'update' END
                       FROM old_f o WHERE o.key = s.key""")
        cur.execute("UPDATE stg_f SET fid = nextval(pg_get_serial_sequence('core.feature', 'id')), kind = 'new' WHERE fid IS NULL")
        cur.execute('SELECT count(*) FROM stg_f')
        nf = cur.fetchone()[0]
        cur.execute("SELECT kind, count(*) FROM stg_f GROUP BY 1")
        kinds = dict(cur.fetchall())
        # 人工改過的：這一版的形狀不寫進來（先留一份給衝突表）
        cur.execute("CREATE TEMP TABLE stg_g0 ON COMMIT DROP AS SELECT g.* FROM stg_g g JOIN stg_f f ON f.key = g.key AND f.kind = 'keep'")
        cur.execute("DELETE FROM stg_g g USING stg_f f WHERE f.key = g.key AND f.kind = 'keep'")
        cur.execute("UPDATE stg_g SET gid = nextval(pg_get_serial_sequence('core.geom', 'id'))")
        ng = cur.rowcount
        step(f'COPY 與取號（{nf} 個圖徵：新增 {kinds.get("new", 0)}、更新 {kinds.get("update", 0)}、人工改過不動 {kinds.get("keep", 0)}；{ng} 個幾何）')
        # 人工改過的：這一版的內容寫進匯入衝突（待確認；同一來源系列的待處理衝突只留一筆，0004）
        cur.execute("""INSERT INTO core.import_conflict (feature_id, path, current_value, current_src, incoming_value, incoming_src)
                       SELECT f.fid, 'import:trnwtr',
                              jsonb_build_object('name', x.name, 'status', x.status, 'version', x.version), 'manual',
                              jsonb_build_object('name', NULLIF(f.name, ''), 'type_code', f.type_code, 'attrs', f.attrs,
                                'geoms', (SELECT jsonb_agg(jsonb_build_object('role', g.role, 'source', g.source,
                                            'geojson', ST_AsGeoJSON(ST_Transform(ST_SetSRID(ST_GeomFromWKB(decode(g.geom, 'hex')), 3826), 4326), 9)::jsonb))
                                          FROM stg_g0 g WHERE g.key = f.key)),
                              current_setting('fgis.source')
                       FROM stg_f f JOIN core.feature x ON x.id = f.fid
                       WHERE f.kind = 'keep'
                       ON CONFLICT (feature_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND feature_id IS NOT NULL
                       DO UPDATE SET incoming_value = EXCLUDED.incoming_value, incoming_src = EXCLUDED.incoming_src, detected_at = now()""")
        n_conf = cur.rowcount
        # 來源已經沒有的：不動，也列進衝突表
        cur.execute("""INSERT INTO core.import_conflict (feature_id, path, current_value, current_src, incoming_value, incoming_src)
                       SELECT o.fid, 'import:missing', jsonb_build_object('name', x.name, 'status', x.status), 'import',
                              jsonb_build_object('missing', true), current_setting('fgis.source')
                       FROM old_f o JOIN core.feature x ON x.id = o.fid
                       WHERE NOT EXISTS (SELECT 1 FROM stg_f f WHERE f.key = o.key) AND x.status <> 'merged'
                       ON CONFLICT (feature_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND feature_id IS NOT NULL
                       DO UPDATE SET incoming_src = EXCLUDED.incoming_src, detected_at = now()""")
        n_missing = cur.rowcount
        # 沒人改過的舊內容拿掉（圖徵本身與外部識別碼留著，編號不變）：名稱、分類、形狀
        cur.execute("""CREATE TEMP TABLE upd_g ON COMMIT DROP AS
                       SELECT DISTINCT fg.geom_id AS gid FROM core.feature_geom fg JOIN stg_f f ON f.fid = fg.feature_id WHERE f.kind = 'update'""")
        cur.execute("""DELETE FROM core.feature_name n USING stg_f f WHERE f.kind = 'update' AND n.feature_id = f.fid""")
        cur.execute("""DELETE FROM core.feature_geom fg USING stg_f f WHERE f.kind = 'update' AND fg.feature_id = f.fid""")
        cur.execute("""DELETE FROM core.geom g USING upd_g u WHERE g.id = u.gid
                       AND NOT EXISTS (SELECT 1 FROM core.feature_geom x WHERE x.geom_id = g.id)""")
        cur.execute("""UPDATE core.feature x SET name = NULLIF(f.name, ''), attrs = f.attrs FROM stg_f f WHERE f.kind = 'update' AND x.id = f.fid""")
        cur.execute("""UPDATE core.feature_class c SET type_code = f.type_code FROM stg_f f
                       WHERE f.kind = 'update' AND c.feature_id = f.fid AND c.is_primary AND c.type_code IS DISTINCT FROM f.type_code""")
        step(f'舊內容換新（更新 {kinds.get("update", 0)}）；人工改過列入待確認 {n_conf}、來源已沒有 {n_missing}')
        cur.execute("""INSERT INTO core.feature (id, name, attrs) OVERRIDING SYSTEM VALUE
                       SELECT fid, NULLIF(name, ''), attrs FROM stg_f WHERE kind = 'new'""")
        cur.execute("""INSERT INTO core.feature_class (feature_id, type_code, is_primary) SELECT fid, type_code, true FROM stg_f WHERE kind = 'new'""")
        cur.execute(f"""INSERT INTO core.geom (id, geom, source_code, method_code) OVERRIDING SYSTEM VALUE
                       SELECT gid, {store4326.TO_STORE}, source, method FROM stg_g""")
        # 0059：併進形狀的部分（水利署河道面補上的 OSM 面）記在合成紀錄；那一部分沒有自己的形狀，from_geom_id 空白
        cur.execute("""INSERT INTO core.geom_dissolved (geom_id, source_code, method_code, area_m2, why, dissolved_by)
                       SELECT g.gid, d ->> 'source', d ->> 'method', (d ->> 'area_m2')::double precision, d ->> 'why', current_setting('fgis.source')
                       FROM stg_g g CROSS JOIN LATERAL jsonb_array_elements(g.dissolved) d WHERE g.dissolved IS NOT NULL""")
        step('圖徵、分類、幾何')
        # 中心線先連（代表點取第一個非主點的幾何，落在線上）；主點優先由 feature_rep_point 決定
        cur.execute("""INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom)
                       SELECT f.fid, g.gid, g.role, g.min_zoom FROM stg_g g JOIN stg_f f ON f.key = g.key ORDER BY g.ord""")
        # 單線（0049、0050，決策紀錄第 23 條）：圖徵沒有面時中心線標單線；有面的在面的邊界切開，面外那段標單線
        # （規則在資料庫 core.split_centerline_by_surface；人工改過的 keep 不動）
        cur.execute("""UPDATE core.feature_geom fg SET as_shape = true FROM stg_f f
                       WHERE f.kind <> 'keep' AND fg.feature_id = f.fid AND fg.role = 'centerline'
                         AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = f.fid AND s.role = 'surface')""")
        n_single = cur.rowcount
        cur.execute("""SELECT COALESCE(sum(core.split_centerline_by_surface(f.fid)), 0) FROM stg_f f WHERE f.kind <> 'keep'""")
        n_cut = cur.fetchone()[0]
        print(f'  單線：沒有面的中心線 {n_single} 條、在面的邊界切開 {n_cut} 條', flush=True)
        cur.execute("""INSERT INTO core.external_id (scheme, external_id, source_code, feature_id)
                       SELECT 'FGIS_TRNWTR', key, source, fid FROM stg_f WHERE kind = 'new'""")
        cur.execute("""INSERT INTO core.feature_name (feature_id, name, name_type)
                       SELECT f.fid, n.name, n.name_type FROM stg_n n JOIN stg_f f ON f.key = n.key WHERE f.kind <> 'keep'""")
        n_names = cur.rowcount
        step(f'幾何連結、外部識別碼、別名 {n_names}')
        cur.execute('SET CONSTRAINTS ALL IMMEDIATE')
        step('完整性檢查（延遲觸發器）')
        set_session(cur, change_log='keys')
        cur.execute('SELECT core.refresh_village_codes()')
        print(f'  村里代碼與代表點重算：{cur.fetchone()[0]} 筆', flush=True)
        step('村里代碼重算')
        cur.execute("""SELECT count(*) FROM core.v_rep_point_mismatch m JOIN stg_f f ON f.fid = m.id""")
        n_bad = cur.fetchone()[0]
        # 沒有代表點就不會出現在地圖上（0060 起不再匯入路線：路線自己不存幾何，原本排除）
        cur.execute("""SELECT count(*) FROM stg_f f JOIN core.feature x ON x.id = f.fid WHERE x.rep_point IS NULL""")
        n_null = cur.fetchone()[0]
        step(f'代表點檢查（不一致 {n_bad}、沒有代表點 {n_null}）')
        if n_bad or n_null:
            conn.rollback()
            sys.exit(f'代表點不一致 {n_bad} 筆、沒有代表點 {n_null} 筆：地圖上會少這些圖徵，已 ROLLBACK')
        cur.execute("""SELECT t.name_zh, count(*) FROM stg_f f JOIN core.feature_type t ON t.code = f.type_code GROUP BY 1 ORDER BY 2 DESC""")
        for name, n in cur.fetchall():
            print(f'    {name}：{n:,}')
        # 差異清單（使用者要求「差異列出來」）：人工改過不動、來源已經沒有的逐筆列出
        cur.execute("""SELECT 'keep', f.key, f.fid, x.name FROM stg_f f JOIN core.feature x ON x.id = f.fid WHERE f.kind = 'keep'
                       UNION ALL
                       SELECT 'missing', o.key, o.fid, x.name FROM old_f o JOIN core.feature x ON x.id = o.fid
                       WHERE NOT EXISTS (SELECT 1 FROM stg_f f WHERE f.key = o.key) AND x.status <> 'merged'
                       ORDER BY 1, 2""")
        diff = cur.fetchall()
        with open(OUT / 'import_diff.csv', 'w', encoding='utf-8', newline='') as fh:
            w = csv.writer(fh)
            w.writerow(['kind', 'key', 'feature_id', 'name'])
            w.writerows(diff)
        print(f'  差異清單：{OUT / "import_diff.csv"}（人工改過不動 {sum(1 for d in diff if d[0] == "keep")}、'
              f'來源已沒有 {sum(1 for d in diff if d[0] == "missing")}；內容在 core.import_conflict，path import:trnwtr、import:missing）')
        if trial:
            conn.rollback()
            per = (time.time() - t_all) / max(nf, 1) * 1000
            print(f'\n試算：{nf} 個圖徵共 {time.time() - t_all:.1f} s，每個 {per:.1f} ms。已 ROLLBACK，未留資料。')
            return
        conn.commit()
    with psycopg.connect(autocommit=True) as conn:
        conn.execute('VACUUM ANALYZE core.feature')
        conn.execute('VACUUM ANALYZE core.geom')
        conn.execute('VACUUM ANALYZE core.feature_geom')
    print(f'\n完成，總耗時 {time.time() - t_all:.1f} s')


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'prepare':
        prepare()
    elif len(sys.argv) > 1 and sys.argv[1] == 'load':
        load(trial=int(sys.argv[sys.argv.index('--trial') + 1]) if '--trial' in sys.argv else None,
             sources=tuple(sys.argv[sys.argv.index('--sources') + 1].split(',')) if '--sources' in sys.argv else SOURCES,
             replace='--replace' in sys.argv)
    else:
        sys.exit(__doc__)
