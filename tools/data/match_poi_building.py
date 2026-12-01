"""試作：OSM 地標與臺中市建物的配對分析（決策紀錄第 6 條的配對規則）。

用法（在專案根目錄，需 shapely、pyproj）：
    python tools/data/match_poi_building.py

輸入（皆在 data/，不進版控）：
    data/work/bld_old8.pkl                                   原臺中市 8 區建物（資料來源紀錄 W01）
    data/raw/osm_poi/2026-10-08_taichung_old8/osm_poi.json   OSM 地標候選（D03）
輸出 data/work/match_<RUN>/：
    summary.json             各規則、各結果的筆數與距離分布
    links.csv                每個地標的配對結果（自動成立或待確認）
    pending.geojson          待確認地標（WGS84，QGIS 直接開）
    pending_buildings.geojson 待確認地標周邊的候選建物（WGS84）

這是試作分析，不寫入資料庫；規則調整後重跑即可。
"""
import collections
import csv
import json
import pathlib
import pickle
import statistics

from pyproj import Transformer
from shapely import STRtree, prepared, wkb
from shapely.geometry import Point, mapping
from shapely.ops import transform as shp_transform, unary_union

ROOT = pathlib.Path(__file__).resolve().parents[2]
RUN = '2026-10-08c'  # A03：量販店判斷、大廈安全檢查、只有點的區塊改用承租；A01、A02 的輸出保留
OUT = ROOT / 'data' / 'work' / f'match_{RUN}'
NEAR_M = 10  # 地標在建物外時，搜尋候選建物的距離上限（公尺）
SNAP_M = 2   # 建物外此距離內、且範圍內只有一棟建物時，視為在該建物內（A01：建物外點的 P25 為 1.39 m）

# ---- 規則：OSM 標籤 → 配對方式 ----
# exclude：街道設施等非地標；building_name：OSM 上有名稱的建物，名稱屬於建物本身
# dedicated：專用建物（連結建物面為「範圍」）；site：區塊（範圍應為區塊面）；tenant：承租（「坐落於」）
EXCLUDE = {
    'amenity': {'parking_space', 'bench', 'toilets', 'parking_entrance', 'parcel_locker', 'shelter',
                'drinking_water', 'motorcycle_parking', 'vending_machine', 'bicycle_parking', 'waste_basket',
                'recycling', 'charging_station', 'atm', 'telephone', 'post_box', 'clock', 'bicycle_rental',
                'waste_disposal', 'fountain', 'loading_dock', 'water_point', 'smoking_area',
                'public_bookcase', 'library_dropoff', 'shower', 'bbq', 'stage', 'give_box', 'photo_booth'},
    'leisure': {'pitch', 'track', 'playground', 'fitness_station', 'garden', 'picnic_table', 'swimming_pool',
                'bleachers', 'firepit', 'bird_hide'},
    'tourism': {'artwork', 'information', 'viewpoint', 'picnic_site', 'checkpoint'},
    'public_transport': {'platform', 'stop_position'},
    'shop': {'vacant'},
}
DEDICATED = {
    'shop': {'department_store', 'mall', 'wholesale'},
    'amenity': {'cinema', 'theatre', 'place_of_worship', 'library', 'townhall', 'police', 'fire_station',
                'bus_station', 'marketplace', 'community_centre', 'arts_centre', 'courthouse', 'post_office',
                'crematorium', 'funeral_hall', 'conference_centre'},
    'leisure': {'sports_hall', 'ice_rink'},
    'tourism': {'museum', 'hotel'},
    'railway': {'station'},
    'public_transport': {'station'},
    'office': {'government'},
}
SITE = {
    'amenity': {'school', 'university', 'college', 'kindergarten', 'hospital', 'grave_yard', 'parking', 'prison'},
    'leisure': {'park', 'stadium', 'sports_centre', 'nature_reserve', 'golf_course', 'schoolyard', 'dog_park'},
    'tourism': {'zoo', 'theme_park', 'camp_site'},
}
# 主力：同一棟建物內若有一個主力，它取得「範圍」，其他專用建物類地標（如影城）改為坐落於（A01 發現 1）
ANCHOR = {'shop': {'mall', 'department_store', 'wholesale'}}

# 量販店與超市（A01 發現 2）：OSM 都標 shop=supermarket，以品牌代碼為主、名稱為備援判斷
# 2026-10 家樂福已更名：量販 → 萬家福、超市 → 樂家康，OSM 資料多半尚未跟上（已知資料問題 K01）
HYPERMARKET_WIKIDATA = {'Q3117359': '家樂福集團', 'Q4648764': '愛買'}
SUPERMARKET_WIKIDATA = {'Q2689639': '家樂福超市'}
HYPERMARKET_NAMES = ('萬家福', '家樂福', '愛買', '大潤發', '大買家')  # 名稱含「超市」者除外
SUPERMARKET_NAMES = ('超市', '樂家康', '全聯', '美廉社', '楓康', '裕毛屋', '頂好', '里仁')

# 主力的安全檢查：主力所在建物為大廈（樓層 ≥ 6）且同棟地標 ≥ 10 → 待確認（可能只承租低樓層）
TOWER_FLOORS = 6
TOWER_LANDMARKS = 10
KEY_ORDER = ['railway', 'public_transport', 'shop', 'amenity', 'tourism', 'leisure', 'office',
             'healthcare', 'historic', 'building']


def primary_tag(tags):
    for k in KEY_ORDER:
        if k in tags:
            return k, tags[k]
    return '?', None


def retail_format(tags):
    """shop=supermarket 的業態：('hypermarket'|'supermarket'|None, 判斷依據)。"""
    if tags.get('shop') != 'supermarket':
        return None, None
    wd = tags.get('brand:wikidata', '')
    if wd in HYPERMARKET_WIKIDATA:
        return 'hypermarket', 'wikidata'
    if wd in SUPERMARKET_WIKIDATA:
        return 'supermarket', 'wikidata'
    text = tags.get('name', '') + ' ' + tags.get('brand', '')
    if any(k in text for k in SUPERMARKET_NAMES):
        return 'supermarket', 'name'
    if any(k in text for k in HYPERMARKET_NAMES):
        return 'hypermarket', 'name'
    return 'supermarket', 'default'


def policy(tags):
    k, v = primary_tag(tags)
    if not tags.get('name'):
        return 'exclude', k, v  # 沒有名稱的不當地標（多為停車格、長椅等）
    if v in EXCLUDE.get(k, ()):
        return 'exclude', k, v
    if k == 'building':
        return 'building_name', k, v
    if k == 'historic':
        return 'dedicated', k, v
    if v in DEDICATED.get(k, ()):
        return 'dedicated', k, v
    if retail_format(tags)[0] == 'hypermarket':
        return 'dedicated', k, v  # 量販店：專用建物且為主力
    if v in SITE.get(k, ()):
        return 'site', k, v
    return 'tenant', k, v


def load_site_polygons(to3826):
    """讀 fetch_osm_sites.py 下載的區塊形狀；way 取封閉環，relation 以 outer 成員組面（inner 挖洞）。"""
    from shapely.geometry import LineString, Polygon
    from shapely.ops import linemerge, polygonize
    path = ROOT / 'data/raw/osm_sites/2026-10-08_taichung_old8/osm_sites.json'
    out = {}
    elements = json.load(open(path, encoding='utf-8'))['elements']
    # 2026-10-08 快照的 relation 缺 members（`out tags` 所致），以補下載的 relations_geom.json 取代
    fix = path.with_name('relations_geom.json')
    if fix.exists():
        rel = {e['id']: e for e in json.load(open(fix, encoding='utf-8'))['elements']}
        elements = [rel.get(e['id'], e) if e['type'] == 'relation' else e for e in elements]
    for e in elements:
        tags = e.get('tags', {})
        try:
            if e['type'] == 'way' and len(e.get('geometry', [])) >= 4:
                g = Polygon([to3826(c['lon'], c['lat']) for c in e['geometry']])
            elif e['type'] == 'relation':
                rings = {'outer': [], 'inner': []}
                for m in e.get('members', []):
                    if m.get('type') == 'way' and m.get('geometry') and m.get('role') in rings:
                        rings[m['role']].append(LineString([to3826(c['lon'], c['lat']) for c in m['geometry']]))
                outer = unary_union(list(polygonize(linemerge(rings['outer'])))) if rings['outer'] else None
                if outer is None or outer.is_empty:
                    continue
                inner = unary_union(list(polygonize(linemerge(rings['inner'])))) if rings['inner'] else None
                g = outer.difference(inner) if inner is not None and not inner.is_empty else outer
            else:
                continue
        except Exception:  # noqa: BLE001 — 形狀不完整（被範圍切斷）的就略過，統計時另計
            continue
        if not g.is_valid:
            g = g.buffer(0)
        if g.is_empty or g.area == 0:
            continue
        k, v = primary_tag(tags)
        out[f"{e['type']}/{e['id']}"] = {'geom': g, 'tag': f'{k}={v}', 'name': tags.get('name', '')}
    return out


def site_result(q, sites):
    """區塊類：OSM 本身是 way／relation 就用自己的形狀；是 node 就找包含它、同標籤的區塊形狀。"""
    own = sites.get(q['osm'])
    if own:
        q['site_osm'], q['site_area'] = q['osm'], round(own['geom'].area)
        return 'auto_site_polygon'
    tag = f"{q['key']}={q['value']}"
    hits = [sid for sid, s in sites.items() if s['tag'] == tag and s['geom'].contains(q['pt'])]
    if len(hits) == 1:
        q['site_osm'], q['site_area'] = hits[0], round(sites[hits[0]]['geom'].area)
        return 'auto_site_polygon_contains'
    return 'pending_need_site_polygon' if not hits else 'pending_multi_site'


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    d = pickle.load(open(ROOT / 'data' / 'work' / 'bld_old8.pkl', 'rb'))
    area = prepared.prep(unary_union([wkb.loads(g) for _, g in d['towns'].values()]))
    bld = d['bld']
    geoms = [wkb.loads(b[7]) for b in bld]
    tree = STRtree(geoms)
    to3826 = Transformer.from_crs('EPSG:4326', 'EPSG:3826', always_xy=True).transform
    to4326 = Transformer.from_crs('EPSG:3826', 'EPSG:4326', always_xy=True).transform

    els = json.load(open(ROOT / 'data/raw/osm_poi/2026-10-08_taichung_old8/osm_poi.json', encoding='utf-8'))['elements']
    pois = []
    for e in els:
        c = e if e['type'] == 'node' else e.get('center')
        if not c:
            continue
        x, y = to3826(c['lon'], c['lat'])
        p = Point(x, y)
        if not area.contains(p):
            continue
        tags = e.get('tags', {})
        pol, k, v = policy(tags)
        pois.append({'osm': f"{e['type']}/{e['id']}", 'name': tags.get('name', ''), 'key': k, 'value': v,
                     'policy': pol, 'pt': p, 'retail': retail_format(tags),
                     'anchor': v in ANCHOR.get(k, ()) or retail_format(tags)[0] == 'hypermarket'})

    sites = load_site_polygons(to3826)

    # 每個地標：落在哪些建物內；不在任何建物內時找最近建物距離
    for q in pois:
        if q['policy'] == 'exclude':
            continue
        # intersects：點剛好落在建物邊線上也算在內
        hits = [int(i) for i in tree.query(q['pt'], predicate='intersects')]
        q['inside'], q['snapped'] = hits, False
        if hits:
            q['dist'] = 0.0
            q['near'] = hits
        else:
            i = int(tree.nearest(q['pt']))
            q['dist'] = round(geoms[i].distance(q['pt']), 2)
            q['near'] = [int(j) for j in tree.query(q['pt'].buffer(NEAR_M), predicate='intersects')]
            within_snap = [int(j) for j in tree.query(q['pt'].buffer(SNAP_M), predicate='intersects')]
            if q['policy'] != 'site' and len(within_snap) == 1:
                q['inside'], q['snapped'] = within_snap, True  # 2 公尺內只有一棟：視為在其中

    # 每棟建物內的地標（依規則分類；主力另計）
    per_bld = collections.defaultdict(lambda: collections.Counter())
    for q in pois:
        if q['policy'] != 'exclude' and len(q.get('inside', [])) == 1:
            per_bld[q['inside'][0]][q['policy']] += 1
            if q['anchor']:
                per_bld[q['inside'][0]]['anchor'] += 1

    # 決定結果
    for q in pois:
        pol = q['policy']
        if pol == 'exclude':
            q['result'] = 'excluded'
            continue
        ins = q['inside']
        snap = '_snap2m' if q['snapped'] else ''
        if pol == 'site':
            q['result'] = site_result(q, sites)
            if q['result'] == 'pending_need_site_polygon' and q['osm'].startswith('node/'):
                # 只有點、找不到區塊形狀：多為建物內的設施（地下停車場入口、幼兒園），改用承租規則（A02 新發現 1）
                pol = 'tenant'
                snap += '_site_fallback'
            else:
                continue
        if len(ins) > 1:
            q['result'] = 'pending_multi_building'      # 點落在重疊的多個建物面
        elif len(ins) == 1:
            b = per_bld[ins[0]]
            if pol == 'tenant':
                q['result'] = 'auto_located_in' + snap
            elif pol == 'dedicated':
                total = sum(v for kk, v in b.items() if kk != 'anchor')
                if q['anchor'] and bld[ins[0]][4] >= TOWER_FLOORS and total >= TOWER_LANDMARKS:
                    q['result'] = 'pending_anchor_in_tower'  # 大廈裡的主力：擁有整棟或只承租低樓層，需人工確認
                elif b['anchor'] == 1:
                    # 有唯一主力：主力取得範圍，其他專用建物類改為坐落於
                    q['result'] = ('auto_footprint_anchor' if q['anchor'] else 'auto_located_in_under_anchor') + snap
                elif b['anchor'] == 0 and b['dedicated'] == 1:
                    q['result'] = 'auto_footprint' + snap
                else:
                    q['result'] = 'pending_shared_building'
            elif pol == 'building_name':
                q['result'] = ('auto_building_name' + snap) if b['building_name'] == 1 else 'pending_shared_building'
        elif q['dist'] <= NEAR_M:
            q['result'] = 'pending_outside_near'
        else:
            q['result'] = 'standalone_point'            # 附近沒有建物：只有點的地標

    # ---- 統計 ----
    cnt = collections.Counter((q['policy'], q['result']) for q in pois)
    dists = sorted(q['dist'] for q in pois if q['policy'] != 'exclude' and q['dist'] > 0)

    def pct(xs, p):
        return round(xs[min(len(xs) - 1, int(len(xs) * p))], 2) if xs else None

    bld_hist = collections.Counter(min(sum(c.values()), 6) for c in per_bld.values())
    summary = {
        'run': RUN, 'near_m': NEAR_M,
        'buildings': len(bld), 'pois_in_old8': len(pois),
        'by_policy': dict(collections.Counter(q['policy'] for q in pois)),
        'by_policy_result': {f'{a}/{b}': n for (a, b), n in sorted(cnt.items())},
        'outside_distance_m': {'n': len(dists), 'p25': pct(dists, .25), 'p50': pct(dists, .5),
                               'p75': pct(dists, .75), 'p90': pct(dists, .9),
                               'le_2m': sum(1 for x in dists if x <= 2), 'le_5m': sum(1 for x in dists if x <= 5),
                               'le_10m': sum(1 for x in dists if x <= 10), 'gt_50m': sum(1 for x in dists if x > 50)},
        'by_result': dict(collections.Counter(q['result'] for q in pois if q['policy'] != 'exclude')),
        'site_polygons_loaded': len(sites),
        'retail_format': {f'{f}/{m}': n for (f, m), n in sorted(collections.Counter(
            q['retail'] for q in pois if q['policy'] != 'exclude' and q['retail'][0]).items())},
        'site_area_m2': (lambda a: {'n': len(a), 'p50': pct(a, .5), 'p90': pct(a, .9), 'max': a[-1] if a else None})(
            sorted(q['site_area'] for q in pois if q.get('site_area'))),
        'buildings_with_landmarks': len(per_bld),
        'landmarks_per_building_hist(6=6+)': dict(sorted(bld_hist.items())),
        'top_values_by_policy': {
            pol: collections.Counter(f'{q["key"]}={q["value"]}' for q in pois if q['policy'] == pol).most_common(15)
            for pol in ('dedicated', 'site', 'tenant', 'building_name')},
    }
    (OUT / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=1), encoding='utf-8')

    with open(OUT / 'links.csv', 'w', newline='', encoding='utf-8-sig') as f:
        w = csv.writer(f)
        w.writerow(['osm', 'name', 'key', 'value', 'policy', 'result', 'building_ids', 'dist_m', 'site_osm', 'site_area_m2'])
        for q in pois:
            if q['policy'] == 'exclude':
                continue
            ids = q['inside'] or q['near']
            w.writerow([q['osm'], q['name'], q['key'], q['value'], q['policy'], q['result'],
                        ' '.join(str(bld[i][0]) for i in ids), q['dist'], q.get('site_osm', ''), q.get('site_area', '')])

    pend = [q for q in pois if q.get('result', '').startswith('pending')]
    feats, cand = [], set()
    for q in pend:
        ids = q['inside'] or q['near']
        cand.update(ids)
        feats.append({'type': 'Feature', 'geometry': mapping(shp_transform(to4326, q['pt'])),
                      'properties': {'osm': q['osm'], 'name': q['name'], 'tag': f'{q["key"]}={q["value"]}',
                                     'policy': q['policy'], 'result': q['result'], 'dist_m': q['dist'],
                                     'building_ids': ' '.join(str(bld[i][0]) for i in ids)}})
    (OUT / 'pending.geojson').write_text(json.dumps({'type': 'FeatureCollection', 'features': feats},
                                                    ensure_ascii=False), encoding='utf-8')
    bfeats = [{'type': 'Feature', 'geometry': mapping(shp_transform(to4326, geoms[i])),
               'properties': {'id': bld[i][0], 'b1b': bld[i][2], 'b1c': bld[i][3], 'floors': bld[i][4],
                              'year': bld[i][5], 'town': bld[i][6]}} for i in sorted(cand)]
    (OUT / 'pending_buildings.geojson').write_text(json.dumps({'type': 'FeatureCollection', 'features': bfeats},
                                                              ensure_ascii=False), encoding='utf-8')
    print(json.dumps(summary, ensure_ascii=False, indent=1))


if __name__ == '__main__':
    main()
