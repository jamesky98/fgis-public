"""產生鄉鎮市區、村里英文名稱的 SQL（migration 0109 的 ref.district_name_en；決策紀錄第 40 條 L3）。

來源（資料來源紀錄 D02、D05，下載與解壓見各節）：
  鄉鎮市區：data/raw/nlsc_town_1120317/extracted/TOWN_MOI_1120317.dbf 的 TOWNCODE、TOWNENG（368 筆）
  村里：    data/raw/nlsc_village_3826/extracted/VILLAGE_NLSC_121_1150817.dbf 的 VILLCODE、VILLENG（7,690 筆；
            未編定村里沒有英文名稱，不輸出）
只讀代碼與英文欄位（中文欄位的編碼不用管）。輸出依代碼排序，同一份資料重跑結果相同。

用法（專案根目錄）：
  .venv\\Scripts\\python tools\\data\\gen_district_name_en.py > 輸出.sql
輸出的 VALUES 貼進 migration（已套用的 migration 不能改：資料更新時新增下一號，用同一段 ON CONFLICT 更新）。
"""
import os
import re
import struct
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')
TOWN = os.path.join(ROOT, 'data', 'raw', 'nlsc_town_1120317', 'extracted', 'TOWN_MOI_1120317.dbf')
VILLAGE = os.path.join(ROOT, 'data', 'raw', 'nlsc_village_3826', 'extracted', 'VILLAGE_NLSC_121_1150817.dbf')


def read_dbf(path, want):
    """讀 dBASE III 檔，只取 want 裡的欄位（ASCII 內容）。"""
    with open(path, 'rb') as f:
        hdr = f.read(32)
        n, hlen, rlen = struct.unpack('<IHH', hdr[4:12])
        fields = []
        while True:
            d = f.read(32)
            if d[0] == 0x0D:
                break
            fields.append((d[:11].split(b'\0')[0].decode('ascii'), d[16]))
        missing = set(want) - {name for name, _ in fields}
        if missing:
            sys.exit(f'{path} 沒有欄位 {sorted(missing)}')
        f.seek(hlen)
        rows = []
        for _ in range(n):
            r = f.read(rlen)
            if len(r) < rlen:
                sys.exit(f'{path} 筆數不足（表頭 {n} 筆）')
            if r[0:1] == b'*':   # 已刪除的紀錄
                continue
            pos, row = 1, {}
            for name, ln in fields:
                if name in want:
                    row[name] = r[pos:pos + ln].decode('latin-1').strip()
                pos += ln
            rows.append(row)
    return rows


def clean(name):
    # 英文名稱是 ASCII 加少數拉丁字母（如 ü）；dBASE 存 UTF-8 時用 latin-1 讀進來要轉回
    try:
        name = name.encode('latin-1').decode('utf-8')
    except UnicodeDecodeError:
        sys.exit(f'英文名稱不是 UTF-8：{name!r}')
    if not re.fullmatch(r"[A-Za-zÀ-ɏ .'()-]+", name):
        sys.exit(f'英文名稱有預期以外的字元：{name!r}')
    return name


def main():
    out = {}
    for r in read_dbf(TOWN, {'TOWNCODE', 'TOWNENG'}):
        code, en = r['TOWNCODE'], r['TOWNENG']
        if not re.fullmatch(r'[0-9]{8}', code) or not en:
            sys.exit(f'鄉鎮市區資料不對：{r}')
        out[code] = clean(en)
    n_town = len(out)
    n_skip = 0
    for r in read_dbf(VILLAGE, {'VILLCODE', 'VILLENG', 'TOWNCODE'}):
        code, en = r['VILLCODE'], r['VILLENG']
        if not re.fullmatch(r'[0-9A-Z]{11}', code) or code[:8] != r['TOWNCODE']:
            sys.exit(f'村里資料不對：{r}')
        if code[:8] not in out:
            sys.exit(f'村里 {code} 的鄉鎮市區不在鄉鎮市區檔裡')
        if not en:
            n_skip += 1   # 未編定村里
            continue
        out[code] = clean(en)
    sys.stdout.reconfigure(encoding='utf-8', newline='\n')
    print(f'-- 由 tools/data/gen_district_name_en.py 產生：鄉鎮市區 {n_town} 筆、村里 {len(out) - n_town} 筆（未編定村里 {n_skip} 筆沒有英文名稱）')
    items = sorted(out.items())
    for i, (code, en) in enumerate(items):
        sep = ',' if i < len(items) - 1 else ''
        print("  ('{}', '{}'){}".format(code, en.replace("'", "''"), sep))


if __name__ == '__main__':
    main()
