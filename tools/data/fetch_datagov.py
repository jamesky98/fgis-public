"""從政府資料開放平臺（data.gov.tw）下載資料集的所有資源，並記錄取得過程（資料來源紀錄用）。

用法（在專案根目錄，Windows 用 .venv\\Scripts\\python）：
    python tools/data/fetch_datagov.py list                      # 列出下面 DATASETS 的資源（不下載）
    python tools/data/fetch_datagov.py fetch T01                 # 下載 T01 的全部資源
    python tools/data/fetch_datagov.py fetch T01 --only shp,zip  # 只下載格式或網址含這些字的資源
    python tools/data/fetch_datagov.py fetch T01 --follow-index  # 資源是 CSV 索引（內含下載網址，如臺中市的資料）時，連它列的檔一起下載

輸出到 data/raw/<代號>/<今天（臺灣時間）>/（data/ 不進版控）：
    dataset.json      平臺的資料集詮釋資料（原樣保存）
    <檔名>            下載的資源；Google Drive 的大檔以 confirm=t 下載
    manifest.json     每個檔的網址、下載時間（UTC）、大小、SHA-256，給資料來源紀錄使用

資料集的資源清單有兩條路取得：先試平臺的資料集 API；不行就下載平臺的「全部資料集清單」CSV（datasets/export/csv）找這個識別碼。
兩條路的欄位名稱都以實際回應為準，所以先跑 list 看清楚再 fetch。
"""
import csv
import hashlib
import io
import json
import pathlib
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone

# 這次納入交通、水系（決策紀錄第 20 條補充；使用者 2026-10-16 選定來源）
DATASETS = {
    'T01': ('177459', '臺中市各類道路圖(最新版114年成果)：道路面、道路中心線、特殊道路面、道路交叉點（1/1000，SHP）'),
    'T02': ('73220', '臺灣鐵路（國土測繪中心交通路網；SHP 另見國土測繪圖資 e 商城開放資料專區）'),
    'T03': ('73222', '捷運（國土測繪中心交通路網；SHP 另見國土測繪圖資 e 商城開放資料專區）'),
    'H01': ('25781', '河川河道（經濟部水利署，線）'),
    'H02': ('25780', '河川支流（經濟部水利署，線）'),
}
API = 'https://data.gov.tw/api/v2/rest/dataset/{id}'
EXPORT_CSV = 'https://data.gov.tw/datasets/export/csv'
USER_AGENT = 'fGIS-prototype/0.1'
ROOT = pathlib.Path(__file__).resolve().parents[2]
TW = timezone(timedelta(hours=8))


def now_utc():
    return datetime.now(timezone.utc).isoformat(timespec='seconds')


def get(url, timeout=120):
    # 水利署的資源網址含空格（?sort=_importdate asc），urllib 不接受；已編碼的 %xx 保留不動
    url = urllib.parse.quote(url, safe=":/?&=%#+@,;~!$'()*[]")
    req = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read(), r.headers, r.geturl()


def resources_from_api(ds_id):
    """資料集 API：回傳 (詮釋資料, [{url, format, desc}])。欄位名稱以實際回應為準，認不得就回 None"""
    try:
        body, _, _ = get(API.format(id=ds_id), timeout=60)
        meta = json.loads(body)
    except Exception as e:  # noqa: BLE001 —— 任何失敗都改走第二條路
        print(f'  資料集 API 失敗：{e}')
        return None, None
    res = meta.get('result', meta)
    dist = res.get('distribution') or res.get('resources') or []
    out = []
    for d in dist:
        url = d.get('resourceDownloadUrl') or d.get('downloadURL') or d.get('uri') or d.get('url')
        if url:
            out.append({'url': url, 'format': d.get('resourceFormat') or d.get('format') or '',
                        'desc': d.get('resourceDescription') or d.get('resourceDesc') or d.get('description') or ''})
    return meta, out or None


_export_cache = None


def resources_from_export(ds_id):
    """全部資料集清單 CSV（約數十 MB，只下載一次）：找識別碼那一列的下載網址"""
    global _export_cache
    if _export_cache is None:
        print('  下載全部資料集清單（datasets/export/csv）…')
        try:
            body, _, _ = get(EXPORT_CSV, timeout=600)
        except Exception as e:  # noqa: BLE001
            print(f'  全部資料集清單也失敗：{e}（網路連不到 data.gov.tw？）')
            _export_cache = []
            return None, None
        _export_cache = list(csv.DictReader(io.StringIO(body.decode('utf-8-sig'))))
    for row in _export_cache:
        if (row.get('資料集識別碼') or row.get('identifier') or '').strip() == ds_id:
            urls = [u.strip() for u in re.split(r'[;\n]', row.get('資料下載網址') or row.get('downloadURL') or '') if u.strip()]
            fmts = [f.strip() for f in re.split(r'[;\n]', row.get('檔案格式') or '')]
            return row, [{'url': u, 'format': fmts[i] if i < len(fmts) else '', 'desc': ''} for i, u in enumerate(urls)]
    return None, None


def resources(ds_id):
    meta, res = resources_from_api(ds_id)
    if res:
        return meta, res, 'api'
    meta, res = resources_from_export(ds_id)
    return meta, res or [], 'export_csv'


def drive_url(url):
    """Google Drive 分享網址 → 直接下載網址（大檔要 confirm=t；D01 的取得方式）"""
    m = re.search(r'drive\.google\.com/(?:file/d/|open\?id=|uc\?id=)([\w-]+)', url) or re.search(r'[?&]id=([\w-]+)', url)
    if 'drive.google.com' in url and m:
        return f'https://drive.usercontent.google.com/download?id={m.group(1)}&export=download&confirm=t'
    return url


def filename(url, headers, i):
    cd = headers.get('Content-Disposition') or ''
    # http.client 以 Latin-1 解讀標頭；Google Drive 的 filename="…" 是 UTF-8 原始位元組，不還原會變成「114ææ«…」
    try:
        cd = cd.encode('latin-1').decode('utf-8')
    except UnicodeError:
        pass
    m = re.search(r"filename\*=UTF-8''([^;]+)", cd) or re.search(r'filename="?([^";]+)"?', cd)
    name = urllib.parse.unquote(m.group(1)) if m else pathlib.PurePosixPath(urllib.parse.urlparse(url).path).name
    name = re.sub(r'[\\/:*?"<>|]', '_', name or '') or f'resource_{i}'
    return name


def download(url, out_dir, i, manifest):
    real = drive_url(url)
    for attempt in range(1, 5):
        try:
            started = now_utc()
            body, headers, final = get(real, timeout=1800)
            break
        except Exception as e:  # noqa: BLE001
            print(f'    第 {attempt} 次失敗：{e}')
            if attempt == 4:
                manifest['failed'].append({'url': url, 'error': str(e)})
                return None
            time.sleep(2 ** attempt)
    name = filename(final, headers, i)
    if (out_dir / name).exists():
        name = f'{i:02d}_{name}'
    (out_dir / name).write_bytes(body)
    sha = hashlib.sha256(body).hexdigest()
    manifest['files'].append({'file': name, 'url': url, 'download_url': real, 'final_url': final,
                              'requested_at_utc': started, 'bytes': len(body), 'sha256': sha,
                              'content_type': headers.get('Content-Type')})
    print(f'    {name}  {len(body):,} bytes  sha256 {sha[:16]}…')
    return out_dir / name


def cmd_list():
    for code, (ds_id, title) in DATASETS.items():
        print(f'{code}  dataset {ds_id}  {title}')
        _, res, via = resources(ds_id)
        print(f'  （資源清單來自 {via}）')
        for r in res:
            print(f'  - [{r["format"]}] {r["url"]}  {r["desc"]}')
        if not res:
            print('  - 找不到資源：到資料集頁面 https://data.gov.tw/dataset/' + ds_id + ' 確認')


def cmd_fetch(code, only=None, follow_index=False):
    ds_id, title = DATASETS[code]
    day = datetime.now(TW).strftime('%Y-%m-%d')
    out_dir = ROOT / 'data' / 'raw' / f'{code}_datagov_{ds_id}' / day
    out_dir.mkdir(parents=True, exist_ok=True)
    meta, res, via = resources(ds_id)
    (out_dir / 'dataset.json').write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding='utf-8')
    manifest = {'code': code, 'dataset_id': ds_id, 'title': title, 'resource_list_via': via,
                'started_at_utc': now_utc(), 'files': [], 'failed': []}
    keep = [s.lower() for s in (only or '').split(',') if s]
    i = 0
    for r in res:
        if keep and not any(k in (r['format'] + ' ' + r['url']).lower() for k in keep):
            continue
        i += 1
        print(f'  下載 [{r["format"]}] {r["url"]}')
        path = download(r['url'], out_dir, i, manifest)
        # 臺中市的資料集常是 CSV 索引，裡面才是 shp 壓縮檔的網址（D01 的經驗）
        if follow_index and path and path.suffix.lower() == '.csv':
            text = path.read_bytes().decode('utf-8-sig', errors='replace')
            for u in sorted(set(re.findall(r'https?://[^\s,"\']+', text))):
                i += 1
                print(f'  索引裡的檔 {u}')
                download(u, out_dir, i, manifest)
    manifest['finished_at_utc'] = now_utc()
    (out_dir / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding='utf-8')
    print(f'完成：{len(manifest["files"])} 個檔，失敗 {len(manifest["failed"])} 個 → {out_dir}')
    return 1 if manifest['failed'] else 0


def main(argv):
    if len(argv) >= 2 and argv[1] == 'list':
        cmd_list()
        return 0
    if len(argv) >= 3 and argv[1] == 'fetch' and argv[2] in DATASETS:
        only = argv[argv.index('--only') + 1] if '--only' in argv else None
        return cmd_fetch(argv[2], only, '--follow-index' in argv)
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
