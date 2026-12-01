"""產生 db/migrations/0052_shape_zoom_manual.sql（決策紀錄第 24 條 2026-10-24 補充：換成面的級別可以每筆手動指定）。

edit.water 的 view 與 edit.trg_water 要加欄位、加幾行：從 0047 原樣複製本體，再做「恰好一次」的替換
（替換不到或不只一處就中止），避免手抄時漏改或改錯。core.v_shape_zoom、core.v_line_area 從 0051 複製。
用法：python tools/dev/mk_0052.py
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
S47 = (ROOT / 'db/migrations/0047_water_edit.sql').read_text(encoding='utf-8').replace('\r\n', '\n')
S51 = (ROOT / 'db/migrations/0051_overview_lines_road_grades.sql').read_text(encoding='utf-8').replace('\r\n', '\n')


def block(src: str, start: str, end: str) -> str:
    i = src.index(start)
    j = src.index(end, i) + len(end)
    return src[i:j]


def once(text: str, a: str, b: str) -> str:
    n = text.count(a)
    if n != 1:
        raise SystemExit(f'替換「{a[:60]}」出現 {n} 次（必須恰好 1 次）')
    return text.replace(a, b)


shape_zoom = block(S51, 'CREATE OR REPLACE VIEW core.v_shape_zoom AS', ';\n')
# 自動算的式子與手動值的子查詢各寫兩次（都在這個 view 裡）。第一版用 JOIN core.feature＋CROSS JOIN LATERAL 只寫一次，
# NAS 試跑第 194 項從約 1 秒變成 10 分鐘以上（2026-10-24）
AUTO = 'GREATEST(ds.min_zoom, LEAST(24, GREATEST(0, ceil(ln(143010 * s.value / w.width_m) / ln(2)))))'
MANUAL = '(SELECT f.shape_zoom FROM core.feature f WHERE f.id = w.feature_id)'
shape_zoom = once(shape_zoom,
    """SELECT w.feature_id, w.width_m,
       GREATEST(ds.min_zoom,
                LEAST(24, GREATEST(0, ceil(ln(143010 * s.value / w.width_m) / ln(2)))))::smallint AS zoom
FROM core.feature_shape_width w""",
    f"""SELECT w.feature_id, w.width_m,
       COALESCE({MANUAL}, {AUTO})::smallint AS zoom,
       {AUTO}::smallint AS auto_zoom,
       {MANUAL} AS manual_zoom
FROM core.feature_shape_width w""")

line_area = block(S51, 'CREATE OR REPLACE VIEW core.v_line_area AS', ';\n')
line_area = once(line_area,
    """            THEN GREATEST(COALESCE(fg.min_zoom, d.min_zoom), (SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id))""",
    """            THEN COALESCE((SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id), fg.min_zoom, d.min_zoom)""")

water_view = block(S47, 'CREATE OR REPLACE VIEW edit.water AS', ';\n')
water_view = once(water_view,
    """  NULL::geometry AS new_area
FROM core.feature f""",
    """  NULL::geometry AS new_area,
  f.shape_zoom,                                   -- 0052：手動指定的換成面級別（NULL＝自動）
  sz.auto_zoom   AS shape_zoom_auto,              -- 依寬度算的（只讀；沒有中心線或沒有面時 NULL）
  round(sz.width_m::numeric, 1)::double precision AS shape_width_m
FROM core.feature f""")
water_view = once(water_view,
    """WHERE f.status <> 'merged';""",
    """LEFT JOIN core.v_shape_zoom sz ON sz.feature_id = f.id
WHERE f.status <> 'merged';""")

trg = block(S47, 'CREATE OR REPLACE FUNCTION edit.trg_water() RETURNS trigger', '\n$$;\n')
trg = once(trg,
    """  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
""",
    """  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 0052：換成面的級別（手動；NULL＝自動）。面的形狀改了也保留（使用者 2026-10-24）
  IF NEW.shape_zoom IS DISTINCT FROM OLD.shape_zoom THEN
    IF NEW.shape_zoom IS NOT NULL AND NEW.shape_zoom NOT BETWEEN 10 AND 22 THEN
      RAISE EXCEPTION '換成面的級別要在 z10～z22 之間（空白＝依寬度自動算）';
    END IF;
    UPDATE core.feature SET shape_zoom = NEW.shape_zoom WHERE id = fid;
    changed := true;
  END IF;
""")

HEAD = """-- 0052 換成面的級別可以每筆手動指定（決策紀錄第 24 條 2026-10-24 補充）
-- 由 tools/dev/mk_0052.py 產生（edit.water、edit.trg_water 從 0047 原樣複製再改幾行；core.v_shape_zoom、core.v_line_area 從 0051）。
--
-- 問題（0051 部署後實測，試作分析紀錄 A12）：河川的寬度估不準——水利署的河道面輪廓曲折、OSM 的中心線不在河道中間，
-- 四種估法都偏（筏子溪目視約 55 m，算出 26.1、72.5、26.3、10.9 m）；寬的河 z13～15 只是一條細線。道路四種估法一致。
-- 使用者決定（2026-10-24）：每筆可以手動指定換成面的級別，在編輯頁的屬性面板改；面的形狀改了也保留手動值。
--   1. core.feature.shape_zoom：手動指定的級別（NULL＝依寬度自動算）；改了照一般的圖徵異動記紀錄、清圖磚快取
--   2. core.v_shape_zoom：zoom＝手動值，沒有才用自動算的（auto_zoom，分類的面出現級是下限）；手動值不受下限限制
--   3. 面的出現級直接用 core.v_shape_zoom 的級別（0051 是「分類的出現級」與它較大者，手動指定低於下限時中間會空一級）
--   4. edit.water 加 shape_zoom（可改，z10～z22）、shape_zoom_auto、shape_width_m（只讀，編輯頁顯示）
-- 交通的編輯做好之前，道路只能自動算（edit 只有水系）。

SET LOCAL fgis.source = 'seed:0052';
SET LOCAL fgis.reason = '0052 換成面的級別可以每筆手動指定（決策紀錄第 24 條 2026-10-24 補充）';

ALTER TABLE core.feature ADD COLUMN IF NOT EXISTS shape_zoom smallint;
ALTER TABLE core.feature DROP CONSTRAINT IF EXISTS feature_shape_zoom_range;
ALTER TABLE core.feature ADD CONSTRAINT feature_shape_zoom_range CHECK (shape_zoom BETWEEN 0 AND 24);
COMMENT ON COLUMN core.feature.shape_zoom IS
  '手動指定：從第幾級開始畫面、中心線縮小時畫到前一級（NULL＝依面的寬度自動算，core.v_shape_zoom；0052、決策紀錄第 24 條）';

"""

out = (HEAD
       + '-- 換成面的級別：手動指定優先（0051 的本體，加 auto_zoom、manual_zoom 兩欄）\n' + shape_zoom + '\n'
       + '-- 面的出現級直接用 core.v_shape_zoom（0051 的本體，只改這一行）\n' + line_area + '\n'
       + '-- 編輯頁：水系加三欄（0047 的本體）\n' + water_view + '\n'
       + trg + '\n')
dst = ROOT / 'db/migrations/0052_shape_zoom_manual.sql'
dst.write_text(out, encoding='utf-8', newline='\n')
print(f'寫入 {dst.relative_to(ROOT)}（{len(out.splitlines())} 行）')
