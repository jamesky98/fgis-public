"""T01 道路中心線（R0002）的路寬 R2J 能否推出道路面：分布、以路寬緩衝的面與 T01 道路面（R0003）比對（原臺中市 8 區）。

唯讀，只讀 data/raw（資料來源紀錄 T01、D02）。結果見試作分析紀錄 A10。
用法（專案根目錄）：.venv/Scripts/python tools/check/road_width_vs_surface.py .
約 6 分鐘（多數時間在修正 T01 道路面那一個巨大的無效多邊形）。
"""
import collections
import pathlib
import statistics
import sys
import time

import shapefile
import shapely
from pyproj import Transformer
from shapely.geometry import shape
from shapely.ops import transform, unary_union

ROOT = pathlib.Path(sys.argv[1])
RAW = ROOT / 'data/raw/T01_datagov_177459/2026-10-17/extracted'
t0 = time.time()

town = shapefile.Reader(str(ROOT / 'data/raw/nlsc_town_1120317/extracted/TOWN_MOI_1120317.shp'), encoding='utf-8')
names = [f[0] for f in town.fields[1:]]
tr = Transformer.from_crs(3824, 3826, always_xy=True).transform
old8 = unary_union([transform(tr, shape(s.shape.__geo_interface__)) for s in town.iterShapeRecords()
                    if str(dict(zip(names, s.record))['TOWNCODE']) in {f'660000{n:02d}' for n in range(10, 90, 10)}]).buffer(0)
area_prep = shapely.prepared.prep(old8)

r = shapefile.Reader(str(next(RAW.glob('*R0002*.shp'))), encoding='utf-8')
flds = [f[0] for f in r.fields[1:]]
segs = []
for s, rec in zip(r.iterShapes(), r.records()):
    g = shapely.force_2d(shape(s.__geo_interface__))
    if area_prep.intersects(g):
        segs.append((g, dict(zip(flds, rec))))
print(f'8 區內中心線 {len(segs)} 段（{time.time() - t0:.0f} s）')

w = [d['R2J'] for _, d in segs]
bad = [x for x in w if not isinstance(x, (int, float)) or x is None or x <= 0]
good = sorted(float(x) for x in w if isinstance(x, (int, float)) and x and x > 0)
print(f'R2J 無值或 ≤0：{len(bad)} 段；有值 {len(good)} 段')
q = statistics.quantiles(good, n=20)
print(f'  最小 {good[0]}、5% {q[0]}、25% {q[4]}、中位 {statistics.median(good)}、75% {q[14]}、95% {q[18]}、最大 {good[-1]}')
hist = collections.Counter()
for x in good:
    hist['<3' if x < 3 else '3～4' if x < 4 else '4～6' if x < 6 else '6～8' if x < 8 else '8～12' if x < 12 else
         '12～20' if x < 20 else '20～30' if x < 30 else '30～40' if x < 40 else '≥40'] += 1
print('  分布', dict(hist))
lens = sum(g.length for g, _ in segs)
print(f'  總長 {lens / 1000:.1f} km')
for k in ('R2S', 'R2K', 'R2F'):
    print(f'  {k}', collections.Counter(str(d[k]) for _, d in segs).most_common(12))
print('  R2J 為 0 的 R2S：', collections.Counter(str(d['R2S']) for _, d in segs if not (isinstance(d['R2J'], (int, float)) and d['R2J'] > 0)).most_common(8))

# 以路寬一半緩衝（圓頭：段與段接點不留缺口；末端多出半個路寬）
t1 = time.time()
bufs = [g.buffer(float(d['R2J']) / 2, quad_segs=4) for g, d in segs if isinstance(d['R2J'], (int, float)) and d['R2J'] > 0]
gen = unary_union(bufs).intersection(old8)
print(f'緩衝合併 {time.time() - t1:.0f} s；推出的道路面 {gen.area / 1e6:.3f} km²')

f = shapefile.Reader(str(next(RAW.glob('*R0003*.shp'))), encoding='utf-8')
ref = shapely.make_valid(shapely.force_2d(shape(f.shape(0).__geo_interface__)))
ref = shapely.union_all([p for p in shapely.get_parts(ref) if p.geom_type in ('Polygon', 'MultiPolygon')])
ref = ref.intersection(old8)
print(f'T01 道路面（8 區內）{ref.area / 1e6:.3f} km²（{time.time() - t0:.0f} s）')
inter = gen.intersection(ref).area
print(f'重疊 {inter / 1e6:.3f} km²；IoU {inter / gen.union(ref).area:.3f}；'
      f'推出的面有 {inter / gen.area:.1%} 落在 T01 道路面內；T01 道路面有 {inter / ref.area:.1%} 被推出的面涵蓋')

# 依寬度分組：推出的面落在 T01 道路面內的比例
for lo, hi in ((0, 4), (4, 6), (6, 8), (8, 12), (12, 20), (20, 100)):
    sub = [b for (g, d), b in zip([s for s in segs if isinstance(s[1]['R2J'], (int, float)) and s[1]['R2J'] > 0], bufs)
           if lo <= float(d['R2J']) < hi]
    if not sub:
        continue
    u = unary_union(sub).intersection(old8)
    print(f'  路寬 {lo}～{hi} m：{len(sub)} 段、推出 {u.area / 1e6:.3f} km²，落在 T01 道路面內 {u.intersection(ref).area / u.area:.1%}')
print(f'總時間 {time.time() - t0:.0f} s')
