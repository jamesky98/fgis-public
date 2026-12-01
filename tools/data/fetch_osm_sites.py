"""從 OpenStreetMap 下載試作區「區塊類」地標的範圍形狀（校園、公園、醫院等）。

用法（在專案根目錄）：
    python tools/data/fetch_osm_sites.py            # 下載（可續跑，過舊資料自動重抓）
    python tools/data/fetch_osm_sites.py --merge    # 合併去重，輸出 osm_sites.json 與 manifest.json
    python tools/data/fetch_osm_sites.py --relation-members  # 補抓缺 members 的 relation（2026-10-08 快照用）

與 fetch_osm_poi.py 共用區塊切分、重試、資料時間檢查；差別是：
    - 只取 way 與 relation（區塊要有面），以 `out geom` 取得完整形狀
    - 篩選條件是區塊類標籤（與 match_poi_building.py 的 SITE 對應）
輸出到 data/raw/osm_sites/<RUN_ID>/（不進版控）。資料授權：ODbL 1.0。
"""
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import fetch_osm_poi as base  # noqa: E402

base.RUN_ID = '2026-10-08_taichung_old8'
base.FILTERS = [
    '["amenity"~"^(school|university|college|kindergarten|hospital|grave_yard|parking|prison)$"]',
    '["leisure"~"^(park|stadium|sports_centre|nature_reserve|golf_course|schoolyard|dog_park)$"]',
    '["tourism"~"^(zoo|theme_park|camp_site)$"]',
]
base.OUT = pathlib.Path(__file__).resolve().parents[2] / 'data' / 'raw' / 'osm_sites' / base.RUN_ID
base.TILES = base.OUT / 'tiles'


def query(bb):
    b = '({:.5f},{:.5f},{:.5f},{:.5f})'.format(*bb)
    # 注意：不可寫 `out geom tags`——`tags` 輸出層級不含 relation 的 members，形狀會靜靜消失
    # （2026-10-08 實測 78 筆 relation 全無 members）。用預設的 body 層級：`out geom;`
    return '[out:json][timeout:120];(' + ''.join(f'wr{f}{b};' for f in base.FILTERS) + ');out geom;'


base.query = query

def fetch_relation_members():
    """補下載：既有 osm_sites.json 中缺 members 的 relation，以 `out geom;` 依編號重抓，存成 relations_geom.json。"""
    import json
    import urllib.parse
    import urllib.request
    src = json.loads((base.OUT / 'osm_sites.json').read_text(encoding='utf-8'))['elements']
    ids = [e['id'] for e in src if e['type'] == 'relation' and 'members' not in e]
    print(f'缺 members 的 relation：{len(ids)} 筆')
    q = f'[out:json][timeout:180];rel(id:{",".join(map(str, ids))});out geom;'
    for attempt in range(base.MAX_ATTEMPTS):
        ep = base.ENDPOINTS[0]  # 只用主站：鏡像資料落後（踩過的坑）
        started = base.now_utc()
        try:
            req = urllib.request.Request(ep, data=urllib.parse.urlencode({'data': q}).encode(),
                                         headers={'User-Agent': base.USER_AGENT})
            raw = urllib.request.urlopen(req, timeout=240).read()
            d = json.loads(raw)
            if base.staleness_days(d['osm3s']['timestamp_osm_base']) > base.MAX_STALENESS_DAYS:
                raise RuntimeError('資料時間過舊')
            (base.OUT / 'relations_geom.json').write_bytes(raw)
            meta = {'requested_at_utc': started, 'endpoint': ep, 'relations_requested': len(ids),
                    'relations_returned': len(d['elements']),
                    'timestamp_osm_base': d['osm3s']['timestamp_osm_base'], 'query': q}
            (base.OUT / 'relations_geom.meta.json').write_text(json.dumps(meta, ensure_ascii=False, indent=1),
                                                               encoding='utf-8')
            print(f'取得 {len(d["elements"])} 筆（第 {attempt + 1} 次），資料時間 {meta["timestamp_osm_base"]}')
            return
        except Exception as ex:  # noqa: BLE001
            print(f'第 {attempt + 1} 次失敗：{str(ex)[:80]}')
            import time
            time.sleep(20 + 10 * attempt)
    sys.exit('[未完成] 補下載失敗，稍後重跑 --relation-members')


if __name__ == '__main__':
    if '--relation-members' in sys.argv:
        fetch_relation_members()
    elif '--merge' in sys.argv:
        base.merge()
        # merge() 寫的檔名是 osm_poi.json，改成 osm_sites.json 以免混淆
        (base.OUT / 'osm_poi.json').replace(base.OUT / 'osm_sites.json')
    else:
        base.fetch()
