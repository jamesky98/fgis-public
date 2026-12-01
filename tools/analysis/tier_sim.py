"""分級試排模擬：套用不同的「分類 → 出現級／名稱級」規則，計算各級畫面負載（試作分析紀錄 A08 第 6 節）。

不動資料庫：讀進目前的實際資料（地標的分類、名稱、精選設定；建物名稱），在記憶體裡套規則計算。
負載 ＝ 地標圖示數 ＋ 名稱字數（radical_law.py 的定義）。精選地標維持目前的提前設定（決策第 12 條）。
規則以分類代碼的前綴比對，最長的前綴優先（與 feature_type_display 的繼承相同）。

用法：.venv\\Scripts\\python tools\\analysis\\tier_sim.py --base http://<NAS>:8088
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import radical_law as rl  # noqa: E402

# ---------------- 規則 ----------------
# 現行（0006 的 feature_type_display）
CURRENT = {
    'LMK': (17, 17),
    'LMK.GOV': (14, 15), 'LMK.EDU.UNIV': (14, 15), 'LMK.EDU.SCHOOL': (14, 16), 'LMK.MED.HOSP': (14, 15),
    'LMK.PUB.PARK': (14, 15), 'LMK.LIFE.HYPER': (14, 15), 'LMK.LIFE.DEPT': (14, 15), 'LMK.LIFE.MALL': (14, 15),
    'LMK.LIFE.WHOLESALE': (14, 15), 'LMK.TRN.STATION': (14, 15), 'LMK.BLDG': (14, 15),
}

# 試排：依「規模與指路價值」分四層，名稱比圖示晚一級出現，讓名稱分散到不同級
TIER_1 = ['LMK.TRN.STATION', 'LMK.EDU.UNIV', 'LMK.MED.HOSP', 'LMK.LIFE.HYPER', 'LMK.LIFE.DEPT', 'LMK.LIFE.MALL',
          'LMK.LIFE.WHOLESALE']
TIER_2 = ['LMK.EDU.SCHOOL', 'LMK.PUB.PARK', 'LMK.GOV', 'LMK.BLDG', 'LMK.EDU.MUSEUM', 'LMK.PUB.THEATRE',
          'LMK.PUB.HERITAGE', 'LMK.PUB.ATTRACTION', 'LMK.EDU.LIB', 'LMK.PUB.SPORT', 'LMK.LIFE.MARKET']
TIER_3 = ['LMK.LIFE.FIN', 'LMK.LIFE.POST', 'LMK.LIFE.SUPER', 'LMK.LIFE.HOTEL', 'LMK.TRN.FUEL', 'LMK.PUB.WORSHIP']


def tiers(t1, t2, t3, rest):
    rules = {'LMK': rest}
    rules.update({k: t1 for k in TIER_1})
    rules.update({k: t2 for k in TIER_2})
    rules.update({k: t3 for k in TIER_3})
    return rules


VARIANTS = {
    '現行': CURRENT,
    '甲：四層，名稱晚一級（14/15、15/16、16/17、17/17）': tiers((14, 15), (15, 16), (16, 17), (17, 17)),
    '乙：四層，名稱同級（14/14、15/15、16/16、17/17）': tiers((14, 14), (15, 15), (16, 16), (17, 17)),
    '丙：四層，第一層名稱晚一級、其餘同級（14/15、15/15、16/16、17/17）': tiers((14, 15), (15, 15), (16, 16), (17, 17)),
    # 甲的微調：公園的圖示留在 z14（市郊 z14 才不會全空），名稱仍在第二層的 z16
    '丁：甲＋公園 14/16': {**tiers((14, 15), (15, 16), (16, 17), (17, 17)), 'LMK.PUB.PARK': (14, 16)},
    # 再加學校（市郊常見、指路價值高）
    '戊：甲＋公園、學校 14/16': {**tiers((14, 15), (15, 16), (16, 17), (17, 17)),
                              'LMK.PUB.PARK': (14, 16), 'LMK.EDU.SCHOOL': (14, 16)},
}


def rule_for(rules, type_code):
    best = None
    for prefix in rules:
        if (type_code == prefix or type_code.startswith(prefix + '.')) and (best is None or len(prefix) > len(best)):
            best = prefix
    return rules[best]


# ---------------- 資料 ----------------
def load_data(base):
    lms = rl.wfs_all(base, 'landmark_point',
                     ['id', 'name', 'short_name', 'label_field', 'type_code', 'min_zoom', 'max_zoom', 'label_min_zoom', 'is_featured'])
    blds = rl.wfs_all(base, 'building',
                      ['id', 'name', 'short_name', 'label_field', 'min_zoom', 'max_zoom', 'label_min_zoom', 'has_landmark_point'],
                      cql='name IS NOT NULL')
    return lms, blds


def window_ids(base, window):
    """範圍（一張 z14 圖磚）內有哪些圖徵：取 z17 的圖磚（地標全部出現、建物名稱也在）"""
    rl.WINDOW = window
    wminx, wminy, wmaxx, wmaxy = rl.tile_bounds(*rl.WINDOW)
    in_win = {'landmark_point': set(), 'building': set()}
    for layer, fn in (('landmark_point', 'tile_landmark_point'), ('building', 'tile_building')):
        for tz, tx, ty in rl.window_tiles(17):
            code, data = rl.http_get(f'{base}/tiles/{fn}/{tz}/{tx}/{ty}')
            if code == 200 and data:
                for fid, _, (mx, my) in rl.decode_first_vertex(data, layer, tz, tx, ty):
                    if wminx <= mx < wmaxx and wminy <= my < wmaxy:
                        in_win[layer].add(fid)
    return in_win


def simulate(rules, lms, blds, ids=None):
    """回傳 {z: stats}；ids 給定時只算這些圖徵（市中心視窗）"""
    res = {}
    for z in rl.ZOOMS:
        st = rl.empty_stats()
        for r in lms:
            if ids is not None and r['id'] not in ids['landmark_point']:
                continue
            if r['is_featured']:
                mz, lz = r['min_zoom'], r['label_min_zoom']        # 精選維持目前的提前設定
            else:
                mz, lz = rule_for(rules, r['type_code'])
            if mz <= z:
                st['icons'] += 1
                if lz <= z:
                    rl.add_label(st, rl.label_of(r), 'lm')
        for r in blds:
            if ids is not None and r['id'] not in ids['building']:
                continue
            if rl.shown(r, z) and not r.get('has_landmark_point') and (r.get('label_min_zoom') or 0) <= z:
                rl.add_label(st, rl.label_of(r), 'bld')
        res[z] = st
    return res


def main():
    sys.stdout.reconfigure(errors='replace')
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--base', required=True)
    ap.add_argument('--window', action='append', metavar='14/X/Y',
                    help='要比較的範圍（一張 z14 圖磚），可重複；預設臺中車站一帶 14/13684/7059')
    args = ap.parse_args()
    base = args.base.rstrip('/')
    lms, blds = load_data(base)
    print(f'資料：地標 {len(lms):,}、有名稱的建物 {len(blds):,}')
    windows = [tuple(int(v) for v in w.split('/')) for w in (args.window or ['14/13684/7059'])]

    zs = [z for z in rl.ZOOMS if z >= 13]
    for window in windows:
        in_win = window_ids(base, window)
        print(f'\n## 範圍 {"/".join(map(str, window))}（2.4 km 見方；地標 {len(in_win["landmark_point"]):,}、'
              f'建物 {len(in_win["building"]):,}）：每張 256 px 圖磚的負載（圖示＋字數）；括號內為圖示數')
        print('| 排法 | ' + ' | '.join(f'z{z}' for z in zs) + ' | 最擠／最空 |')
        print('|---|' + '---|' * len(zs) + '---|')
        for name, rules in VARIANTS.items():
            w = simulate(rules, lms, blds, in_win)
            per = {z: (rl.load(w[z]) / (4 ** (z - 14)) if z >= 14 else rl.load(w[z])) for z in zs}
            icons = {z: (w[z]['icons'] / (4 ** (z - 14)) if z >= 14 else w[z]['icons']) for z in zs}
            tiled = [per[z] for z in zs if z >= 14]
            ratio = f'{max(tiled) / min(tiled):.1f} 倍' if min(tiled) > 0 else '—'
            print(f'| {name} | ' + ' | '.join(f'{per[z]:.1f}（{icons[z]:.1f}）' for z in zs) + f' | {ratio} |')

    print('\n## 全試作區：負載（圖示＋字數）；括號內為圖示數')
    print('| 排法 | ' + ' | '.join(f'z{z}' for z in zs) + ' |')
    print('|---|' + '---|' * len(zs))
    for name, rules in VARIANTS.items():
        g = simulate(rules, lms, blds)
        print(f'| {name} | ' + ' | '.join(f'{rl.load(g[z]):,}（{g[z]["icons"]:,}）' for z in zs) + ' |')

    print('\nz13 以下只有精選地標，各排法相同（z13 欄為整個視窗的數量，不是每張圖磚）')


if __name__ == '__main__':
    main()
