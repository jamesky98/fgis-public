"""從 OpenStreetMap 下載試作區的水域面（河道、湖泊、埤塘、滯洪池）與水道線（河川、溝渠、排水）。

用法（在專案根目錄）：
    python tools/data/fetch_osm_water.py            # 下載（可續跑，過舊資料自動重抓）
    python tools/data/fetch_osm_water.py --merge    # 合併去重，輸出 osm_water.json 與 manifest.json

水系的來源（使用者 2026-10-16 選定，決策紀錄第 20 條補充）：河川中心線用水利署的「河川河道」「河川支流」
（fetch_datagov.py H01、H02）；**水域面用 OSM**。水道線（waterway=*）也一併下載：綠川、柳川這類市區排水
水利署的圖層可能沒有，匯入時再比對決定要不要用。
與 fetch_osm_poi.py 共用區塊切分、重試、資料時間檢查；以 `out geom;` 取完整形狀（不可寫 `out geom tags`，
relation 的 members 會不見，見 fetch_osm_sites.py）。輸出到 data/raw/osm_water/<RUN_ID>/（不進版控）。資料授權：ODbL 1.0。
"""
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import fetch_osm_poi as base  # noqa: E402

base.RUN_ID = '2026-10-16_taichung_old8'
base.FILTERS = [
    # 面：水體、河道範圍、水庫與滯洪池
    '["natural"="water"]',
    '["waterway"="riverbank"]',
    '["landuse"~"^(reservoir|basin)$"]',
    # 線：河川、溪流、運河、溝渠、排水
    '["waterway"~"^(river|stream|canal|drain|ditch)$"]',
]
base.OUT = pathlib.Path(__file__).resolve().parents[2] / 'data' / 'raw' / 'osm_water' / base.RUN_ID
base.TILES = base.OUT / 'tiles'


def query(bb):
    b = '({:.5f},{:.5f},{:.5f},{:.5f})'.format(*bb)
    return '[out:json][timeout:180];(' + ''.join(f'wr{f}{b};' for f in base.FILTERS) + ');out geom;'


base.query = query

if __name__ == '__main__':
    if '--merge' in sys.argv:
        base.merge()
        # merge() 寫的檔名是 osm_poi.json，改成 osm_water.json 以免混淆
        (base.OUT / 'osm_poi.json').replace(base.OUT / 'osm_water.json')
        # manifest 的說明沿用 fetch_osm_poi 的文字（地標候選、out center），改成這支實際的查詢
        mf = base.OUT / 'manifest.json'
        m = json.loads(mf.read_text(encoding='utf-8'))
        m['dataset'] = 'OpenStreetMap 水域面與水道線（原臺中市 8 區外接矩形）'
        m['method'] = 'Overpass API，way／relation 篩選後 out geom（完整形狀；relation 帶成員形狀）'
        m['output'] = 'osm_water.json'
        mf.write_text(json.dumps(m, ensure_ascii=False, indent=1), encoding='utf-8')
    else:
        base.fetch()
