"""從 OpenStreetMap（Overpass API）下載試作區的地標候選資料。

用法（在專案根目錄）：
    python tools/data/fetch_osm_poi.py            # 下載（可中斷，重跑只補抓還沒成功的區塊）
    python tools/data/fetch_osm_poi.py --merge    # 合併各區塊、去重，輸出 osm_poi.json 與 manifest.json

輸出到 data/raw/osm_poi/<RUN_ID>/（data/ 不進版控）：
    query_template.overpassql   實際送出的查詢樣板
    tiles/tile_<列>_<行>.json   各區塊原始回應，另附 .meta.json（端點、時間、筆數、OSM 資料時間）
    osm_poi.json                合併去重後的元素
    manifest.json               本次下載的完整紀錄，給資料來源紀錄與詮釋資料使用

範圍是原臺中市 8 區的外接矩形，篩成 8 區要在後續處理做（矩形含部分鄰區）。
Overpass 公用伺服器常忙碌（504、Dispatcher timeout），所以切成小區塊、逐塊重試、可續跑。
資料授權：ODbL 1.0，使用時須標示「© OpenStreetMap contributors」。
"""
import json
import pathlib
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone

RUN_ID = '2026-10-08_taichung_old8'
# 原臺中市 8 區外接矩形（由鄉鎮市區界線 TOWN_MOI_1120317 計算，TWD97 經緯度）
SOUTH, WEST, NORTH, EAST = 24.1045, 120.5743, 24.2193, 120.8026
ROWS, COLS = 3, 6
FILTERS = [
    '["amenity"]', '["shop"]', '["tourism"]', '["leisure"]', '["office"]',
    '["healthcare"]', '["historic"]', '["railway"="station"]',
    '["public_transport"="station"]', '["building"]["name"]',
]
ENDPOINTS = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
]
# 不放個人資訊（帳號、信箱）
USER_AGENT = 'fGIS-prototype/0.1'
MAX_ATTEMPTS = 8
# 鏡像伺服器的資料可能落後數月（2026-10-08 實測：kumi.systems、private.coffee 停在 2026-05-31），
# 回應的資料時間比現在早超過這個天數就當作失敗，避免同一份資料混入不同時間點。
MAX_STALENESS_DAYS = 2

OUT = pathlib.Path(__file__).resolve().parents[2] / 'data' / 'raw' / 'osm_poi' / RUN_ID
TILES = OUT / 'tiles'


def bbox(i, j):
    s = SOUTH + (NORTH - SOUTH) * i / ROWS
    n = SOUTH + (NORTH - SOUTH) * (i + 1) / ROWS
    w = WEST + (EAST - WEST) * j / COLS
    e = WEST + (EAST - WEST) * (j + 1) / COLS
    return s, w, n, e


def query(bb):
    b = '({:.5f},{:.5f},{:.5f},{:.5f})'.format(*bb)
    return '[out:json][timeout:120];(' + ''.join(f'nwr{f}{b};' for f in FILTERS) + ');out center tags;'


def now_utc():
    return datetime.now(timezone.utc).isoformat(timespec='seconds')


def staleness_days(stamp, ref=None):
    """資料時間比參考時間早幾天。ref 為下載當時（既有區塊用 meta 的 requested_at_utc），
    不可用「現在」——否則日後重跑會把已記錄雜湊的快照全部判為過期而覆蓋。"""
    t = datetime.fromisoformat(stamp.replace('Z', '+00:00'))
    r = datetime.fromisoformat(ref.replace('Z', '+00:00')) if ref else datetime.now(timezone.utc)
    return (r - t).total_seconds() / 86400


def fetch():
    TILES.mkdir(parents=True, exist_ok=True)
    template = query((0, 0, 0, 0)).replace('(0.00000,0.00000,0.00000,0.00000)', '(<S>,<W>,<N>,<E>)')
    (OUT / 'query_template.overpassql').write_text(template, encoding='utf-8')
    failed = []
    for i in range(ROWS):
        for j in range(COLS):
            path = TILES / f'tile_{i}_{j}.json'
            meta_path = TILES / f'tile_{i}_{j}.meta.json'
            if path.exists() and not meta_path.exists():
                print(f'區塊 {i},{j}：缺少 .meta.json（上次可能中途中斷），重新下載', flush=True)
            elif path.exists():
                old = json.loads(meta_path.read_text(encoding='utf-8'))
                if staleness_days(old['timestamp_osm_base'], old['requested_at_utc']) <= MAX_STALENESS_DAYS:
                    print(f'區塊 {i},{j}：已下載，略過', flush=True)
                    continue
                print(f'區塊 {i},{j}：既有資料時間 {old["timestamp_osm_base"]} 過舊，重新下載', flush=True)
            bb = bbox(i, j)
            for attempt in range(MAX_ATTEMPTS):
                ep = ENDPOINTS[attempt % len(ENDPOINTS)]
                started = now_utc()
                try:
                    req = urllib.request.Request(ep, data=urllib.parse.urlencode({'data': query(bb)}).encode(),
                                                 headers={'User-Agent': USER_AGENT})
                    raw = urllib.request.urlopen(req, timeout=200).read()
                    d = json.loads(raw)
                    stamp = d['osm3s']['timestamp_osm_base']
                    if staleness_days(stamp) > MAX_STALENESS_DAYS:
                        raise RuntimeError(f'資料時間 {stamp} 過舊')
                    path.write_bytes(raw)
                    meta = {'tile': [i, j], 'bbox_swne': bb, 'endpoint': ep, 'attempt': attempt + 1,
                            'requested_at_utc': started, 'elements': len(d['elements']),
                            'timestamp_osm_base': d['osm3s']['timestamp_osm_base']}
                    (TILES / f'tile_{i}_{j}.meta.json').write_text(json.dumps(meta, ensure_ascii=False, indent=1), encoding='utf-8')
                    print(f'區塊 {i},{j}：{len(d["elements"])} 筆（第 {attempt + 1} 次，{ep.split("/")[2]}）', flush=True)
                    break
                except Exception as ex:  # noqa: BLE001 — 伺服器忙碌的錯誤型態很多，一律重試
                    print(f'區塊 {i},{j}：第 {attempt + 1} 次失敗（{ep.split("/")[2]}：{str(ex)[:80]}）', flush=True)
                    time.sleep(10 + 5 * attempt)
            else:
                failed.append((i, j))
            time.sleep(3)
    if failed:
        print(f'\n[未完成] {len(failed)} 個區塊失敗：{failed}。稍後重跑同一指令即可補抓。')
        sys.exit(1)
    print('\n全部區塊已下載，接著執行 --merge')


def merge():
    metas, elements = [], {}
    for i in range(ROWS):
        for j in range(COLS):
            p = TILES / f'tile_{i}_{j}.json'
            if not p.exists():
                sys.exit(f'[未完成] 缺少區塊 {i},{j}，先執行下載')
            metas.append(json.loads((TILES / f'tile_{i}_{j}.meta.json').read_text(encoding='utf-8')))
            for el in json.loads(p.read_text(encoding='utf-8'))['elements']:
                elements[(el['type'], el['id'])] = el  # 區塊邊界上的元素會重複出現
    out = OUT / 'osm_poi.json'
    out.write_text(json.dumps({'elements': list(elements.values())}, ensure_ascii=False), encoding='utf-8')
    by_type = {}
    for t, _ in elements:
        by_type[t] = by_type.get(t, 0) + 1
    stamps = sorted({m['timestamp_osm_base'] for m in metas})
    manifest = {
        'dataset': 'OpenStreetMap 地標候選（原臺中市 8 區外接矩形）',
        'license': 'ODbL 1.0；標示「© OpenStreetMap contributors」',
        'method': 'Overpass API，nwr 篩選後 out center tags；ways/relations 只取中心點與標籤',
        'filters': FILTERS,
        'bbox_swne': [SOUTH, WEST, NORTH, EAST],
        'grid': [ROWS, COLS],
        'user_agent': USER_AGENT,
        'merged_at_utc': now_utc(),
        'timestamp_osm_base_range': [stamps[0], stamps[-1]],
        'elements_total_dedup': len(elements),
        'elements_by_type': by_type,
        'tiles': metas,
    }
    (OUT / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=1), encoding='utf-8')
    print(json.dumps({k: v for k, v in manifest.items() if k != 'tiles'}, ensure_ascii=False, indent=1))


if __name__ == '__main__':
    merge() if '--merge' in sys.argv else fetch()
