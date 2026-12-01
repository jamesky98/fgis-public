"""試作資料匯入：原臺中市 8 區的村里、建物、OSM 地標（決策紀錄第 2～11 條；資料表設計第 4 節）。

兩個階段：

    python tools/data/import_pilot.py prepare
        不連資料庫。讀 data/raw 與 data/work，整理成 data/work/import_<RUN>/ 下的 CSV（幾何為 WKB hex），印出統計。

    python tools/data/import_pilot.py load [--trial N] [--from village|building|osm|village_code]
        連資料庫寫入。連線取自環境變數 PGHOST、PGPORT、PGDATABASE、PGUSER、PGPASSWORD（密碼不要寫進檔案或指令列）。
        --trial N：只取 N 棟建物，在交易內寫入、強制執行延遲檢查、量時間，最後 ROLLBACK（不留資料），用來推算全量耗時。
        --from 步驟：從該步驟開始（各步驟各自 commit；前面步驟已完成時用來續跑）。

設計重點：
- 分類由資料庫的 core.feature_type_mapping 決定（規則只寫一處）；只有 shop=supermarket 的量販或超市
  由本腳本依 A03 規則（match_poi_building.retail_format）給提示，再以品牌代碼對照覆核。
- 大量寫入用 COPY 進暫存表，再以整批 SQL 寫入；圖徵與幾何的 id 先向 identity 序列取號（OVERRIDING SYSTEM VALUE），
  才能在一批 SQL 裡把外部識別碼對回內部 id。
- 首次匯入：建物用 fgis.change_log=keys、fgis.defer_village=on，最後一次 core.refresh_village_codes()。
- 已匯入過（external_id 已存在）就中止：重新匯入的更新路徑（core.apply_import_*）尚未在本腳本實作。
"""
import csv
import json
import os
import pathlib
import pickle
import sys
import time

import shapefile
from pyproj import Transformer
from shapely import make_valid, wkb
from shapely.geometry import MultiPolygon, Point, Polygon, shape

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import match_poi_building as mpb  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
RUN = '2026-10-08'
OUT = ROOT / 'data' / 'work' / f'import_{RUN}'
MATCH = ROOT / 'data' / 'work' / 'match_2026-10-08c'          # A03
VILLAGE_SHP = ROOT / 'data/raw/nlsc_village_3826/extracted/VILLAGE_NLSC_121_1150817'
OSM_POI = ROOT / 'data/raw/osm_poi/2026-10-08_taichung_old8/osm_poi.json'
OSM_SITES = ROOT / 'data/raw/osm_sites/2026-10-08_taichung_old8/osm_sites.json'

SRC_VILLAGE = 'nlsc_village:1150817'
SRC_BLD = 'tc_bld:114'
SRC_OSM = 'osm:2026-10-08'

# 決策紀錄第 10 條：試作階段以 OSM 標籤自動判斷「地標性建物」
# （2026-10-27 起取消：0054 拿掉分類、LMK.BLDG 已淘汰；重跑本腳本前要先拿掉這一段，決策紀錄第 22 條補充）
LANDMARK_BUILDING_TAGS = {'building': {'train_station', 'transportation'}}
# OSM 標籤中保留到 attrs.osm 的鍵（其餘丟棄）
KEEP_OSM_KEYS = ('brand', 'brand:wikidata', 'branch', 'opening_hours', 'phone', 'website', 'name:en',
                 'addr:full', 'addr:city', 'addr:district', 'addr:street', 'addr:housenumber', 'addr:postcode')


def wkb_hex(g):
    return wkb.dumps(g, hex=True, output_dimension=2)


def polygonal(g):
    """修正無效幾何，只留面；回傳 Polygon／MultiPolygon，或 None（修不出面）。"""
    if not g.is_valid:
        g = make_valid(g)
    if g.geom_type in ('Polygon', 'MultiPolygon'):
        return g
    parts = [p for p in getattr(g, 'geoms', []) if p.geom_type in ('Polygon', 'MultiPolygon')]
    polys = []
    for p in parts:
        polys.extend(p.geoms if p.geom_type == 'MultiPolygon' else [p])
    if not polys:
        return None
    return polys[0] if len(polys) == 1 else MultiPolygon(polys)


def write_csv(name, header, rows):
    with open(OUT / name, 'w', newline='', encoding='utf-8') as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    return len(rows)


# ============================================================
# prepare
# ============================================================

def prepare():
    OUT.mkdir(parents=True, exist_ok=True)
    stats = {}

    # 村里：全國 7,690（資料量小，一併載入，之後推廣不必重載）
    r = shapefile.Reader(str(VILLAGE_SHP), encoding='utf-8')
    rows = []
    for sr in r.iterShapeRecords():
        d = sr.record.as_dict()
        g = polygonal(shape(sr.shape.__geo_interface__))
        mp = g if g.geom_type == 'MultiPolygon' else MultiPolygon([g])
        rows.append([d['VILLCODE'], d['COUNTYNAME'], d['TOWNNAME'], d['VILLNAME'] or None, d['NOTE'] or None, wkb_hex(mp)])
    stats['villages'] = write_csv('villages.csv', ['village_code', 'county_name', 'town_name', 'village_name', 'note', 'geom'], rows)

    # 建物：原臺中市 8 區（W01）
    bld = pickle.load(open(ROOT / 'data/work/bld_old8.pkl', 'rb'))['bld']
    rows, fixed, dropped = [], 0, 0
    for (bid, b1a, b1b, b1c, b1d, b1e, town, gwkb) in bld:
        g = wkb.loads(gwkb)
        if not g.is_valid:
            fixed += 1
        g = polygonal(g)
        if g is None:
            dropped += 1
            continue
        attrs = {
            # 房屋型態是分類（0033）：依 raw.B1B 由 TC_BLD_B1B 對照寫進 feature_class，不放屬性
            'structure': b1c if b1c in ('1', '2', '3', '4', '5') else None,
            'floors_above': b1d if isinstance(b1d, int) and b1d > 0 else None,      # 樓層 0 存 NULL
            'raw': {'B1A': b1a, 'B1B': b1b, 'B1C': b1c, 'B1D': b1d, 'B1E': b1e},
        }
        survey_year = 1911 + b1e if isinstance(b1e, int) and b1e > 0 else None     # 民國 → 西元；0 → 未知
        rows.append([str(bid), json.dumps(attrs, ensure_ascii=False), survey_year, wkb_hex(g)])
    stats['buildings'] = write_csv('buildings.csv', ['ext_id', 'attrs', 'survey_year', 'geom'], rows)
    stats['buildings_fixed_invalid'] = fixed
    stats['buildings_dropped_no_polygon'] = dropped

    # OSM 元素索引
    els = {f"{e['type']}/{e['id']}": e for e in json.load(open(OSM_POI, encoding='utf-8'))['elements']}
    to3826 = Transformer.from_crs('EPSG:4326', 'EPSG:3826', always_xy=True).transform
    sites = mpb.load_site_polygons(to3826)

    links = list(csv.DictReader(open(MATCH / 'links.csv', encoding='utf-8-sig')))
    lm_rows, name_rows, rel_rows, site_rows = [], [], [], {}
    counts = {}
    for x in links:
        e = els[x['osm']]
        tags = e.get('tags', {})
        c = e if e['type'] == 'node' else e['center']
        px, py = to3826(c['lon'], c['lat'])
        bids = x['building_ids'].split()
        res, pol = x['result'], x['policy']

        # 建物名稱（含地標性建物）：不另建地標，名稱寫到建物（決策第 10 條）
        is_lmk_bldg = tags.get('building') in LANDMARK_BUILDING_TAGS['building']
        historic_bld = tags.get('historic') == 'building' and res.startswith('auto_footprint') and len(bids) == 1
        if (pol == 'building_name' and res.startswith('auto_building_name')) or historic_bld:
            name_rows.append([bids[0], x['osm'], tags.get('name', ''), 1 if (is_lmk_bldg or historic_bld) else 0])
            counts['building_name' + ('+LMK.BLDG' if (is_lmk_bldg or historic_bld) else '')] = \
                counts.get('building_name' + ('+LMK.BLDG' if (is_lmk_bldg or historic_bld) else ''), 0) + 1
            continue
        if pol == 'building_name':
            counts['building_name_skipped_' + res] = counts.get('building_name_skipped_' + res, 0) + 1
            continue  # 同建物多個名稱、重疊、建物外、只有點：列待確認，不匯入（已知資料問題 K05、K07）

        fmt, _ = mpb.retail_format(tags)
        hint = {'hypermarket': 'LMK.LIFE.HYPER', 'supermarket': 'LMK.LIFE.SUPER'}.get(fmt)
        osm_attrs = {k: tags[k] for k in KEEP_OSM_KEYS if k in tags}
        lm_rows.append([x['osm'], tags.get('name', ''), x['key'], x['value'], hint, tags.get('brand:wikidata'),
                        json.dumps({'osm': osm_attrs}, ensure_ascii=False) if osm_attrs else '{}',
                        wkb_hex(Point(px, py)), res])
        counts[res] = counts.get(res, 0) + 1

        ev = {'rule': pol, 'result': res, 'dist_m': float(x['dist_m'] or 0), 'snapped': '_snap2m' in res}
        if res.startswith('auto_located_in'):
            rel_rows.append([x['osm'], bids[0], 'located_in', 'auto', json.dumps(ev)])
        elif res.startswith('auto_footprint'):
            rel_rows.append([x['osm'], bids[0], 'footprint', 'auto', json.dumps(ev)])
        elif res.startswith('auto_site_polygon'):
            sid = x['site_osm']
            if sid not in site_rows:
                sg = polygonal(sites[sid]['geom'])
                if sg is None:  # 修正後已不是面：只建點，不連範圍
                    counts['site_polygon_unusable'] = counts.get('site_polygon_unusable', 0) + 1
                    continue
                site_rows[sid] = [sid, wkb_hex(sg)]
            rel_rows.append([x['osm'], sid, 'site', 'auto', json.dumps(ev)])
        elif res.startswith('pending') and bids:
            # 待確認：對每個候選建物建一筆 pending 關聯，供人工審核（已知資料問題 K04、K05、K07）
            for b in bids:
                rel_rows.append([x['osm'], b, 'located_in', 'pending', json.dumps(ev)])

    stats['landmarks'] = write_csv('landmarks.csv', ['osm', 'name', 'key', 'value', 'type_hint', 'brand_wikidata',
                                                      'attrs', 'geom', 'result'], lm_rows)
    stats['building_names'] = write_csv('building_names.csv', ['bld_ext_id', 'osm', 'name', 'landmark_building'], name_rows)
    stats['relations'] = write_csv('relations.csv', ['osm', 'target', 'kind', 'review_status', 'evidence'], rel_rows)
    stats['site_polygons'] = write_csv('sites.csv', ['site_osm', 'geom'], list(site_rows.values()))
    stats['landmark_results'] = dict(sorted(counts.items()))
    (OUT / 'prepare_summary.json').write_text(json.dumps(stats, ensure_ascii=False, indent=1), encoding='utf-8')
    print(json.dumps(stats, ensure_ascii=False, indent=1))


# ============================================================
# load
# ============================================================

def copy_csv(cur, table, columns, name, limit=None):
    with open(OUT / name, encoding='utf-8') as f:
        rd = csv.reader(f)
        next(rd)
        with cur.copy(f"COPY {table} ({', '.join(columns)}) FROM STDIN") as cp:
            for i, row in enumerate(rd):
                if limit is not None and i >= limit:
                    break
                cp.write_row([v if v != '' else None for v in row])


def step(label, t0):
    t = time.time()
    print(f'  {label}：{t - t0:.1f} s', flush=True)
    return t


STEPS = ['village', 'building', 'osm', 'village_code']


def set_session(cur, **kv):
    for k, v in kv.items():
        cur.execute('SELECT set_config(%s, %s, true)', (f'fgis.{k}', v))


def load_village(cur):
    set_session(cur, source=SRC_VILLAGE)
    cur.execute('CREATE TEMP TABLE stg_village (village_code text, county_name text, town_name text, '
                'village_name text, note text, geom text) ON COMMIT DROP')
    copy_csv(cur, 'stg_village', ['village_code', 'county_name', 'town_name', 'village_name', 'note', 'geom'],
             'villages.csv')
    cur.execute("""
      INSERT INTO ref.village (village_code, county_name, town_name, village_name, note, geom, source_code)
      SELECT village_code, county_name, town_name, village_name, note,
             ST_SetSRID(ST_GeomFromWKB(decode(geom, 'hex')), 3826), 'D05'
      FROM stg_village
      ON CONFLICT (village_code) DO UPDATE SET county_name = EXCLUDED.county_name, town_name = EXCLUDED.town_name,
        village_name = EXCLUDED.village_name, note = EXCLUDED.note, geom = EXCLUDED.geom, source_code = EXCLUDED.source_code""")
    print(f'村里：{cur.rowcount} 筆')


def load_building(cur, t0, limit=None):
    set_session(cur, source=SRC_BLD, reason=f'import_pilot {RUN}', change_log='keys', defer_village='on')
    cur.execute('CREATE TEMP TABLE stg_bld (ext_id text, attrs jsonb, survey_year int, geom text, '
                'gid bigint, fid bigint) ON COMMIT DROP')
    copy_csv(cur, 'stg_bld', ['ext_id', 'attrs', 'survey_year', 'geom'], 'buildings.csv', limit=limit)
    cur.execute("""UPDATE stg_bld SET gid = nextval(pg_get_serial_sequence('core.geom', 'id')),
                                      fid = nextval(pg_get_serial_sequence('core.feature', 'id'))""")
    n = cur.rowcount
    t0 = step(f'建物 COPY 與取號（{n} 棟）', t0)
    cur.execute("""
      INSERT INTO core.geom (id, geom, source_code, method_code, survey_date, survey_prec)
      OVERRIDING SYSTEM VALUE
      SELECT gid, ST_SetSRID(ST_GeomFromWKB(decode(geom, 'hex')), 3826), 'D01', 'tc_bld',
             CASE WHEN survey_year IS NOT NULL THEN make_date(survey_year, 1, 1) END,
             CASE WHEN survey_year IS NOT NULL THEN 'Y' END
      FROM stg_bld""")
    t0 = step('建物幾何', t0)
    cur.execute("INSERT INTO core.feature (id, attrs) OVERRIDING SYSTEM VALUE SELECT fid, attrs FROM stg_bld")
    # 房屋型態 → 房屋的細類（0033；對照表外或不明的留在 STR.BLD）
    cur.execute("""INSERT INTO core.feature_class (feature_id, type_code, is_primary)
                   SELECT s.fid, COALESCE(m.feature_type_code, 'STR.BLD'), true FROM stg_bld s
                   LEFT JOIN core.feature_type_mapping m ON m.scheme_code = 'TC_BLD_B1B' AND m.external_code = s.attrs::jsonb #>> '{raw,B1B}'""")
    cur.execute("INSERT INTO core.feature_geom (feature_id, geom_id, role) SELECT fid, gid, 'footprint' FROM stg_bld")
    cur.execute("INSERT INTO core.external_id (scheme, external_id, source_code, feature_id) "
                "SELECT 'TC_BLD', ext_id, 'D01', fid FROM stg_bld")
    t0 = step('建物圖徵、分類、連結、外部識別碼', t0)
    cur.execute('SET CONSTRAINTS ALL IMMEDIATE')      # 延遲的完整性檢查在此執行，量出耗時
    t0 = step('完整性檢查（延遲觸發器）', t0)
    cur.execute('SET CONSTRAINTS ALL DEFERRED')
    return n, t0


def load_osm(cur, t0):
    set_session(cur, source=SRC_OSM, reason=f'import_pilot {RUN}', defer_village='on')
    cur.execute('CREATE TEMP TABLE stg_lm (osm text, name text, key text, value text, type_hint text, '
                'brand_wikidata text, attrs jsonb, geom text, result text, gid bigint, fid bigint, type_code text) '
                'ON COMMIT DROP')
    copy_csv(cur, 'stg_lm', ['osm', 'name', 'key', 'value', 'type_hint', 'brand_wikidata', 'attrs', 'geom', 'result'],
             'landmarks.csv')
    # 分類：品牌代碼對照 > 量販／超市提示 > 鍵=值 > 鍵=* > 其他地標（規則在 core.feature_type_mapping）
    cur.execute("""
      UPDATE stg_lm s SET type_code = COALESCE(
        (SELECT m.feature_type_code FROM core.feature_type_mapping m
          WHERE m.scheme_code = 'OSM_BRAND_WIKIDATA' AND m.external_code = s.brand_wikidata LIMIT 1),
        s.type_hint,
        (SELECT m.feature_type_code FROM core.feature_type_mapping m
          WHERE m.scheme_code = 'OSM' AND m.external_code = s.key || '=' || s.value AND m.match_kind <> 'broader'
          ORDER BY CASE m.match_kind WHEN 'exact' THEN 1 WHEN 'narrower' THEN 2 ELSE 3 END LIMIT 1),
        (SELECT m.feature_type_code FROM core.feature_type_mapping m
          WHERE m.scheme_code = 'OSM' AND m.external_code = s.key || '=*' LIMIT 1),
        'LMK.OTH'),
        gid = nextval(pg_get_serial_sequence('core.geom', 'id')),
        fid = nextval(pg_get_serial_sequence('core.feature', 'id'))""")
    cur.execute("""
      INSERT INTO core.geom (id, geom, source_code, method_code) OVERRIDING SYSTEM VALUE
      SELECT gid, ST_SetSRID(ST_GeomFromWKB(decode(geom, 'hex')), 3826), 'D03', 'osm' FROM stg_lm""")
    # 英文名稱（0107；決策紀錄第 40 條）：OSM 的 name:en（attrs.osm 照舊留著原始值）
    cur.execute("""INSERT INTO core.feature (id, name, attrs, name_en) OVERRIDING SYSTEM VALUE
                   SELECT fid, NULLIF(name, ''), attrs, NULLIF(btrim(attrs #>> '{osm,name:en}'), '') FROM stg_lm""")
    cur.execute("INSERT INTO core.feature_class (feature_id, type_code, is_primary) SELECT fid, type_code, true FROM stg_lm")
    cur.execute("INSERT INTO core.feature_geom (feature_id, geom_id, role) SELECT fid, gid, 'anchor' FROM stg_lm")
    cur.execute("INSERT INTO core.external_id (scheme, external_id, source_code, feature_id) SELECT 'OSM', osm, 'D03', fid FROM stg_lm")
    print(f'地標：{cur.rowcount} 筆')
    t0 = step('地標', t0)

    # 區塊面（D04）
    cur.execute('CREATE TEMP TABLE stg_site (site_osm text, geom text, gid bigint) ON COMMIT DROP')
    copy_csv(cur, 'stg_site', ['site_osm', 'geom'], 'sites.csv')
    cur.execute("UPDATE stg_site SET gid = nextval(pg_get_serial_sequence('core.geom', 'id'))")
    cur.execute("""
      INSERT INTO core.geom (id, geom, source_code, method_code) OVERRIDING SYSTEM VALUE
      SELECT gid, ST_SetSRID(ST_GeomFromWKB(decode(geom, 'hex')), 3826), 'D04', 'osm' FROM stg_site""")

    # 關聯：坐落於（含待確認）、共用建物面、區塊面
    # ON CONFLICT 一律指定判斷欄位：feature_class 有可延遲的 EXCLUDE，不能當隱含判斷依據（踩過的坑）
    cur.execute('CREATE TEMP TABLE stg_rel (osm text, target text, kind text, review_status text, evidence jsonb) ON COMMIT DROP')
    copy_csv(cur, 'stg_rel', ['osm', 'target', 'kind', 'review_status', 'evidence'], 'relations.csv')
    cur.execute("""
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, review_status, evidence)
      SELECT l.fid, b.feature_id, 'located_in', r.review_status, r.evidence
      FROM stg_rel r JOIN stg_lm l ON l.osm = r.osm
      JOIN core.external_id b ON b.scheme = 'TC_BLD' AND b.source_code = 'D01' AND b.external_id = r.target
      WHERE r.kind = 'located_in'
      ON CONFLICT (from_feature, to_feature, rel_type) WHERE valid_to IS NULL DO NOTHING""")
    print(f'坐落於關聯（含待確認）：{cur.rowcount} 筆')
    cur.execute("""
      INSERT INTO core.feature_geom (feature_id, geom_id, role)
      SELECT l.fid, fg.geom_id, 'footprint'
      FROM stg_rel r JOIN stg_lm l ON l.osm = r.osm
      JOIN core.external_id b ON b.scheme = 'TC_BLD' AND b.source_code = 'D01' AND b.external_id = r.target
      JOIN core.feature_geom fg ON fg.feature_id = b.feature_id AND fg.role = 'footprint'
      WHERE r.kind = 'footprint'""")
    print(f'共用建物面：{cur.rowcount} 筆')
    cur.execute("""
      INSERT INTO core.feature_geom (feature_id, geom_id, role)
      SELECT l.fid, s.gid, 'site'
      FROM stg_rel r JOIN stg_lm l ON l.osm = r.osm JOIN stg_site s ON s.site_osm = r.target
      WHERE r.kind = 'site'""")
    print(f'區塊面連結：{cur.rowcount} 筆')

    # 建物名稱與地標性建物（決策第 10 條）
    cur.execute('CREATE TEMP TABLE stg_bname (bld_ext_id text, osm text, name text, landmark_building int) ON COMMIT DROP')
    copy_csv(cur, 'stg_bname', ['bld_ext_id', 'osm', 'name', 'landmark_building'], 'building_names.csv')
    cur.execute("""
      WITH n AS (
        SELECT DISTINCT ON (b.feature_id) b.feature_id, s.name
        FROM stg_bname s JOIN core.external_id b ON b.scheme = 'TC_BLD' AND b.source_code = 'D01' AND b.external_id = s.bld_ext_id
        ORDER BY b.feature_id, s.landmark_building DESC, s.osm)
      UPDATE core.feature f SET name = n.name FROM n WHERE f.id = n.feature_id AND f.name IS NULL""")
    print(f'建物名稱：{cur.rowcount} 棟')
    cur.execute("""
      INSERT INTO core.feature_name (feature_id, name, name_type)
      SELECT b.feature_id, s.name, 'alias'
      FROM stg_bname s JOIN core.external_id b ON b.scheme = 'TC_BLD' AND b.source_code = 'D01' AND b.external_id = s.bld_ext_id
      JOIN core.feature f ON f.id = b.feature_id
      WHERE f.name IS DISTINCT FROM s.name""")
    print(f'建物別名（同建物第二個名稱）：{cur.rowcount} 筆')
    cur.execute("""
      INSERT INTO core.feature_class (feature_id, type_code, is_primary)
      SELECT DISTINCT b.feature_id, 'LMK.BLDG', false
      FROM stg_bname s JOIN core.external_id b ON b.scheme = 'TC_BLD' AND b.source_code = 'D01' AND b.external_id = s.bld_ext_id
      WHERE s.landmark_building = 1
      ON CONFLICT (feature_id, type_code) DO NOTHING""")
    print(f'地標性建物：{cur.rowcount} 棟')
    cur.execute("""
      INSERT INTO core.external_id (scheme, external_id, source_code, feature_id)
      SELECT 'OSM', s.osm, 'D03', b.feature_id
      FROM stg_bname s JOIN core.external_id b ON b.scheme = 'TC_BLD' AND b.source_code = 'D01' AND b.external_id = s.bld_ext_id
      ON CONFLICT (scheme, external_id, source_code) DO NOTHING""")
    t0 = step('區塊、關聯、建物名稱', t0)
    cur.execute('SET CONSTRAINTS ALL IMMEDIATE')
    t0 = step('完整性檢查（延遲觸發器）', t0)
    return t0


def load(trial=None, start='village'):
    import psycopg
    if start not in STEPS:
        sys.exit(f'--from 只能是 {STEPS}')
    run = STEPS[STEPS.index(start):]
    for k in ('PGHOST', 'PGPORT', 'PGDATABASE', 'PGUSER', 'PGPASSWORD'):
        if not os.environ.get(k):
            sys.exit(f'缺少環境變數 {k}（密碼請以 $env:PGPASSWORD 設定，不要寫進檔案或指令列）')
    if not (OUT / 'buildings.csv').exists():
        sys.exit('先執行 prepare')

    t0 = t_all = time.time()
    with psycopg.connect(autocommit=False) as conn, conn.cursor() as cur:
        if trial:
            n, t0 = load_building(cur, t0, limit=trial)
            conn.rollback()
            per = (time.time() - t_all) / n * 1000
            print(f'\n試算：{n} 棟共 {time.time() - t_all:.1f} s，每棟 {per:.2f} ms；'
                  f'原臺中市 304,823 棟推估約 {per * 304823 / 1000 / 60:.1f} 分鐘。已 ROLLBACK，未留資料。')
            return

        # 要執行的步驟若已匯入過就中止（重新匯入的更新路徑尚未實作，避免重複）
        for st, src in {'building': 'D01', 'osm': 'D03'}.items():
            if st in run:
                cur.execute('SELECT count(*) FROM core.external_id WHERE source_code = %s', (src,))
                if cur.fetchone()[0]:
                    sys.exit(f'步驟 {st} 已匯入過（external_id 來源 {src} 已存在）；用 --from 從之後的步驟續跑。')
        # 前面的步驟必須已完成
        if 'building' not in run and 'osm' in run:
            cur.execute("SELECT count(*) FROM core.external_id WHERE source_code = 'D01'")
            if not cur.fetchone()[0]:
                sys.exit('建物尚未匯入，不能從 osm 開始')

        if 'village' in run:
            load_village(cur)
            conn.commit()
            t0 = step('村里', t0)
        if 'building' in run:
            _, t0 = load_building(cur, t0)
            conn.commit()
        if 'osm' in run:
            t0 = load_osm(cur, t0)
            conn.commit()
        if 'village_code' in run:
            set_session(cur, change_log='keys')
            cur.execute('SELECT core.refresh_village_codes()')
            print(f'村里代碼：{cur.fetchone()[0]} 筆')
            conn.commit()
            t0 = step('村里代碼重算', t0)
            # rep_point 為 NULL 的圖徵不會出現在地圖上，而且不報錯：重算後必須一筆都不差（0007）
            cur.execute('SELECT count(*) FROM core.v_rep_point_mismatch')
            n_bad = cur.fetchone()[0]
            t0 = step('代表點檢查', t0)
            if n_bad:
                sys.exit(f'代表點與即時計算不一致 {n_bad} 筆（core.v_rep_point_mismatch），地圖上會少這些圖徵')

    with psycopg.connect(autocommit=True) as conn:
        conn.execute('VACUUM ANALYZE core.feature')
        conn.execute('VACUUM ANALYZE core.geom')
        conn.execute('ANALYZE')
        step('VACUUM ANALYZE', t0)
    print(f'\n完成，總耗時 {time.time() - t_all:.1f} s')


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'prepare':
        prepare()
    elif len(sys.argv) > 1 and sys.argv[1] == 'load':
        n = int(sys.argv[sys.argv.index('--trial') + 1]) if '--trial' in sys.argv else None
        frm = sys.argv[sys.argv.index('--from') + 1] if '--from' in sys.argv else 'village'
        load(trial=n, start=frm)
    else:
        sys.exit(__doc__)
